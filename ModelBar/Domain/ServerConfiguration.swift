import Foundation

enum ServerKind: String, Codable, CaseIterable, Hashable, Sendable {
    case mlxLM = "mlx-lm"
    case mlxVLM = "mlx-vlm"
    case lookAtMyQuant = "lookatmyquant"
    case strata = "strata"

    var displayName: String {
        switch self {
        case .mlxLM: "MLX LM"
        case .mlxVLM: "MLX VLM"
        case .lookAtMyQuant: "LookAtMyQuant"
        case .strata: "Strata"
        }
    }

    var executableName: String {
        switch self {
        case .mlxLM: "mlx_lm.server"
        case .mlxVLM: "mlx_vlm.server"
        case .lookAtMyQuant: "lamq"
        case .strata: "strata"
        }
    }

    /// Stock MLX server kinds. LookAtMyQuant is an MLX-family engine but runs
    /// its own `lamq` server, so it is handled separately where `mlx_lm.server`
    /// behavior (module flags, Python shim) does not apply.
    var isMLX: Bool {
        switch self {
        case .mlxLM, .mlxVLM: true
        case .lookAtMyQuant, .strata: false
        }
    }

    /// Whether the runtime executable accepts an API key for its HTTP server.
    /// mlx-vlm reads `MLX_VLM_SERVER_API_KEY`; LookAtMyQuant reads `LAMQ_API_KEY`;
    /// mlx-lm and strata have no such option.
    var supportsAPIKey: Bool {
        switch self {
        case .mlxVLM, .lookAtMyQuant: true
        case .mlxLM, .strata: false
        }
    }

    /// Hugging Face search sources for models this server kind can serve.
    /// MLX-family kinds share the stock MLX org plus the LookAtMyQuant
    /// publisher and tag.
    var defaultHFSearchSources: [HFSearchSource] {
        switch self {
        case .mlxLM, .mlxVLM, .lookAtMyQuant:
            [
                .author("mlx-community"),
                .author("shinmegamiboson"),
                .tag("lookatmyquant"),
            ]
        case .strata:
            [.author("strata-engine")]
        }
    }

    /// Every search source across all runtimes, since the model list is no
    /// longer scoped to a single runtime.
    static var allHFSearchSources: [HFSearchSource] {
        var seen = Set<HFSearchSource>()
        return ServerKind.allCases
            .flatMap(\.defaultHFSearchSources)
            .filter { seen.insert($0).inserted }
    }
}

enum HFSearchSource: Hashable, Sendable {
    case author(String)
    case tag(String)
}

extension ServerKind {
    /// The runtime that should serve a model. Discovery tags LookAtMyQuant
    /// and Strata models explicitly; standard MLX models resolve by modality.
    /// Returns nil when the runtime is unknown (e.g. a manually entered ID),
    /// so the explicit selection is respected.
    static func resolvedRuntime(for model: ModelDescriptor) -> ServerKind? {
        if let runtimeKind = model.runtimeKind {
            return runtimeKind
        }
        switch model.modality {
        case .vision: return .mlxVLM
        case .text: return .mlxLM
        case nil: return nil
        }
    }
}

/// The single client-facing listener shared by every runtime. Clients always
/// connect here; the gateway forwards to whichever backend is active.
struct GatewayProfile: Codable, Hashable, Sendable {
    var host: String
    var port: Int
    var apiKey: String?

    static let `default` = GatewayProfile(host: "127.0.0.1", port: 8080, apiKey: nil)

    init(host: String = "127.0.0.1", port: Int = 8080, apiKey: String? = nil) {
        self.host = host
        self.port = port
        self.apiKey = apiKey
    }

    var endpointURL: URL? {
        URL(string: "http://\(host):\(port)")
    }

    private enum CodingKeys: String, CodingKey {
        case host, port, apiKey
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        host = try container.decodeIfPresent(String.self, forKey: .host) ?? Self.default.host
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? Self.default.port
        apiKey = try container.decodeIfPresent(String.self, forKey: .apiKey)
    }
}

/// Per-runtime launch options. Host/port/API key live on the shared gateway.
struct ServerProfile: Codable, Hashable, Sendable {
    var selectedModelIdentifier: String?
    var maxTokens: Int?
    var additionalArguments: [String]
    var memoryMode: MemoryMode? = nil
    var runtimePath: String? = nil

    var effectiveMemoryMode: MemoryMode {
        memoryMode ?? .max
    }

    static let `default` = ServerProfile(
        selectedModelIdentifier: nil,
        maxTokens: nil,
        additionalArguments: []
    )

    static func `default`(for kind: ServerKind) -> ServerProfile {
        .default
    }
}

struct ServerConfiguration: Codable, Hashable, Sendable {
    var stopServerOnQuit: Bool
    var customModelCachePath: String?
    var manualModels: [ModelDescriptor]
    var removedModelIdentifiers: [String]
    var serverKind: ServerKind
    var gateway: GatewayProfile
    var profiles: [ServerKind: ServerProfile]

    static let `default` = ServerConfiguration(
        stopServerOnQuit: true,
        pythonEnvironmentPath: nil,
        customModelCachePath: nil,
        manualModels: [],
        removedModelIdentifiers: [],
        serverKind: .mlxLM,
        gateway: .default,
        profiles: [:]
    )

    var activeProfile: ServerProfile {
        get { profiles[serverKind] ?? .default(for: serverKind) }
        set { profiles[serverKind] = newValue }
    }

    func runtimePath(for kind: ServerKind) -> String? {
        profiles[kind]?.runtimePath
    }

    var pythonEnvironmentPath: String? {
        get { activeProfile.runtimePath }
        set { updateActiveProfile { $0.runtimePath = newValue } }
    }

    var host: String {
        get { gateway.host }
        set { gateway.host = newValue }
    }

    var port: Int {
        get { gateway.port }
        set { gateway.port = newValue }
    }

    var selectedModelIdentifier: String? {
        get { activeProfile.selectedModelIdentifier }
        set { updateActiveProfile { $0.selectedModelIdentifier = newValue } }
    }

    var maxTokens: Int? {
        get { activeProfile.maxTokens }
        set { updateActiveProfile { $0.maxTokens = newValue } }
    }

    var additionalArguments: [String] {
        get { activeProfile.additionalArguments }
        set { updateActiveProfile { $0.additionalArguments = newValue } }
    }

    var apiKey: String? {
        get { gateway.apiKey }
        set { gateway.apiKey = newValue }
    }

    var effectiveMemoryMode: MemoryMode {
        activeProfile.effectiveMemoryMode
    }

    var endpointURL: URL? {
        gateway.endpointURL
    }

    mutating func updateActiveProfile(_ mutate: (inout ServerProfile) -> Void) {
        var profile = activeProfile
        mutate(&profile)
        profiles[serverKind] = profile
    }

    mutating func updateProfile(for kind: ServerKind, _ mutate: (inout ServerProfile) -> Void) {
        var profile = profiles[kind] ?? .default(for: kind)
        mutate(&profile)
        profiles[kind] = profile
    }

    static func sanitizedAdditionalArguments(_ args: [String], for serverKind: ServerKind) -> (sanitized: [String], removed: [String]) {
        let unsupportedWithValue: Set<String> = serverKind == .mlxLM ? ["--max-kv-size"] : []
        var result: [String] = []
        var removed: [String] = []
        var index = 0
        while index < args.count {
            let arg = args[index]
            if unsupportedWithValue.contains(arg) {
                removed.append(arg)
                if index + 1 < args.count, !args[index + 1].hasPrefix("-") {
                    removed.append(args[index + 1])
                    index += 2
                } else {
                    index += 1
                }
                continue
            }
            if let eqIndex = arg.firstIndex(of: "=") {
                let flag = String(arg[..<eqIndex])
                if unsupportedWithValue.contains(flag) {
                    removed.append(arg)
                    index += 1
                    continue
                }
            }
            result.append(arg)
            index += 1
        }
        return (result, removed)
    }

    private struct DecodedServerProfile: Decodable {
        var host: String?
        var port: Int?
        var apiKey: String?
        var selectedModelIdentifier: String?
        var maxTokens: Int?
        var additionalArguments: [String]?
        var memoryMode: MemoryMode?
        var runtimePath: String?

        private enum CodingKeys: String, CodingKey {
            case host, port, apiKey, selectedModelIdentifier, maxTokens, additionalArguments, memoryMode, runtimePath
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            host = try container.decodeIfPresent(String.self, forKey: .host)
            port = try container.decodeIfPresent(Int.self, forKey: .port)
            apiKey = try container.decodeIfPresent(String.self, forKey: .apiKey)
            selectedModelIdentifier = try container.decodeIfPresent(String.self, forKey: .selectedModelIdentifier)
            maxTokens = try container.decodeIfPresent(Int.self, forKey: .maxTokens)
            additionalArguments = try container.decodeIfPresent([String].self, forKey: .additionalArguments)
            memoryMode = try container.decodeIfPresent(MemoryMode.self, forKey: .memoryMode)
            runtimePath = try container.decodeIfPresent(String.self, forKey: .runtimePath)
        }
    }

    enum CodingKeys: String, CodingKey {
        case host, port, selectedModelIdentifier, maxTokens, additionalArguments
        case stopServerOnQuit, pythonEnvironmentPath, customModelCachePath
        case manualModels, removedModelIdentifiers, serverKind, gateway, profiles
    }

    init(
        stopServerOnQuit: Bool,
        pythonEnvironmentPath: String?,
        customModelCachePath: String?,
        manualModels: [ModelDescriptor] = [],
        removedModelIdentifiers: [String] = [],
        serverKind: ServerKind = .mlxLM,
        gateway: GatewayProfile = .default,
        profiles: [ServerKind: ServerProfile] = [:]
    ) {
        self.stopServerOnQuit = stopServerOnQuit
        self.customModelCachePath = customModelCachePath
        self.manualModels = manualModels
        self.removedModelIdentifiers = removedModelIdentifiers
        self.serverKind = serverKind
        self.gateway = gateway
        self.profiles = profiles
        for kind in ServerKind.allCases where self.profiles[kind] == nil {
            self.profiles[kind] = .default(for: kind)
        }
        if let pythonEnvironmentPath {
            self.profiles[serverKind]?.runtimePath = pythonEnvironmentPath
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        stopServerOnQuit = try container.decodeIfPresent(Bool.self, forKey: .stopServerOnQuit) ?? true
        customModelCachePath = try container.decodeIfPresent(String.self, forKey: .customModelCachePath)
        manualModels = try container.decodeIfPresent([ModelDescriptor].self, forKey: .manualModels) ?? []
        removedModelIdentifiers = try container.decodeIfPresent([String].self, forKey: .removedModelIdentifiers) ?? []
        serverKind = try container.decodeIfPresent(ServerKind.self, forKey: .serverKind) ?? .mlxLM

        let legacyProfiles = try container.decodeIfPresent([ServerKind: DecodedServerProfile].self, forKey: .profiles) ?? [:]
        var mappedProfiles: [ServerKind: ServerProfile] = [:]
        for kind in ServerKind.allCases {
            if let profile = legacyProfiles[kind] {
                mappedProfiles[kind] = ServerProfile(
                    selectedModelIdentifier: profile.selectedModelIdentifier,
                    maxTokens: profile.maxTokens,
                    additionalArguments: profile.additionalArguments ?? [],
                    memoryMode: profile.memoryMode,
                    runtimePath: profile.runtimePath
                )
            } else {
                mappedProfiles[kind] = .default
            }
        }

        let flatHost = try container.decodeIfPresent(String.self, forKey: .host)
        let flatPort = try container.decodeIfPresent(Int.self, forKey: .port)
        let legacyPath = try container.decodeIfPresent(String.self, forKey: .pythonEnvironmentPath)
        if legacyProfiles.isEmpty {
            mappedProfiles[serverKind] = ServerProfile(
                selectedModelIdentifier: try container.decodeIfPresent(String.self, forKey: .selectedModelIdentifier),
                maxTokens: try container.decodeIfPresent(Int.self, forKey: .maxTokens),
                additionalArguments: try container.decodeIfPresent([String].self, forKey: .additionalArguments) ?? [],
                memoryMode: nil,
                runtimePath: legacyPath
            )
        }
        if let legacyPath, !legacyPath.isEmpty {
            // The old flat path applied to the active runtime. Both MLX
            // servers share one Python environment, so carry it to both.
            var targets: [ServerKind] = [serverKind]
            if serverKind == .mlxLM || serverKind == .mlxVLM {
                targets = [.mlxLM, .mlxVLM]
            }
            for kind in targets where mappedProfiles[kind]?.runtimePath == nil {
                mappedProfiles[kind]?.runtimePath = legacyPath
            }
        }
        profiles = mappedProfiles

        if let decodedGateway = try container.decodeIfPresent(GatewayProfile.self, forKey: .gateway) {
            gateway = decodedGateway
        } else {
            let activeLegacy = legacyProfiles[serverKind]
            let fallbackKey = activeLegacy?.apiKey
                ?? ServerKind.allCases.compactMap { legacyProfiles[$0]?.apiKey }.first
            gateway = GatewayProfile(
                host: flatHost ?? activeLegacy?.host ?? GatewayProfile.default.host,
                port: flatPort ?? activeLegacy?.port ?? GatewayProfile.default.port,
                apiKey: fallbackKey
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(stopServerOnQuit, forKey: .stopServerOnQuit)
        try container.encodeIfPresent(pythonEnvironmentPath, forKey: .pythonEnvironmentPath)
        try container.encodeIfPresent(customModelCachePath, forKey: .customModelCachePath)
        try container.encode(manualModels, forKey: .manualModels)
        try container.encode(removedModelIdentifiers, forKey: .removedModelIdentifiers)
        try container.encode(serverKind, forKey: .serverKind)
        try container.encode(gateway, forKey: .gateway)
        try container.encode(profiles, forKey: .profiles)

        // Keep legacy flat fields for compatibility with older builds.
        try container.encode(gateway.host, forKey: .host)
        try container.encode(gateway.port, forKey: .port)
        let profile = activeProfile
        try container.encodeIfPresent(profile.selectedModelIdentifier, forKey: .selectedModelIdentifier)
        try container.encodeIfPresent(profile.maxTokens, forKey: .maxTokens)
        try container.encode(profile.additionalArguments, forKey: .additionalArguments)
    }
}
