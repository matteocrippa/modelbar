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
}

enum HFSearchSource: Hashable, Sendable {
    case author(String)
    case tag(String)
}

/// The high-level engine ecosystem the user picks. MLX groups the two Apple
/// silicon runtimes (mlx-lm for text, mlx-vlm for vision); the concrete runtime
/// is resolved automatically from the selected model. Strata is a separate
/// engine and stays an explicit choice.
enum EngineFamily: String, CaseIterable, Hashable, Sendable {
    case mlx
    case strata

    var displayName: String {
        switch self {
        case .mlx: "MLX"
        case .strata: "Strata"
        }
    }
}

extension ServerKind {
    /// The engine family this concrete runtime belongs to.
    var engineFamily: EngineFamily {
        self == .strata ? .strata : .mlx
    }

    /// The MLX runtime that should serve a model. Returns nil when the kind
    /// must not be changed automatically: Strata is a separate engine
    /// ecosystem, and a model whose runtime is unknown (e.g. a manually
    /// entered ID) respects the explicit selection.
    static func autoResolved(for model: ModelDescriptor, current: ServerKind) -> ServerKind? {
        guard current.engineFamily == .mlx else { return nil }
        if let runtimeKind = model.runtimeKind, runtimeKind.engineFamily == .mlx {
            return runtimeKind
        }
        switch model.modality {
        case .vision: return .mlxVLM
        case .text: return .mlxLM
        case nil: return nil
        }
    }

    /// Concrete MLX runtime to activate when the user explicitly chooses the
    /// MLX engine family, including when crossing into MLX from Strata (where
    /// the current kind is not an MLX runtime). Unknown modality defaults to
    /// mlx-lm; discovered models are re-scanned and corrected after download.
    static func defaultMLXKind(for model: ModelDescriptor?) -> ServerKind {
        guard let model else { return .mlxLM }
        if let runtimeKind = model.runtimeKind, runtimeKind.engineFamily == .mlx {
            return runtimeKind
        }
        return autoResolved(for: model, current: .mlxLM) ?? .mlxLM
    }
}

struct ServerProfile: Codable, Hashable, Sendable {
    var host: String
    var port: Int
    var selectedModelIdentifier: String?
    var maxTokens: Int?
    var additionalArguments: [String]
    var apiKey: String? = nil
    var memoryMode: MemoryMode? = nil

    var effectiveMemoryMode: MemoryMode {
        memoryMode ?? .max
    }

    static let mlxLM = ServerProfile(
        host: "127.0.0.1",
        port: 8080,
        selectedModelIdentifier: nil,
        maxTokens: nil,
        additionalArguments: []
    )

    static let mlxVLM = ServerProfile(
        host: "127.0.0.1",
        port: 8081,
        selectedModelIdentifier: nil,
        maxTokens: nil,
        additionalArguments: []
    )

    static let lookAtMyQuant = ServerProfile(
        host: "127.0.0.1",
        port: 8083,
        selectedModelIdentifier: nil,
        maxTokens: nil,
        additionalArguments: []
    )

    static let strata = ServerProfile(
        host: "127.0.0.1",
        port: 8082,
        selectedModelIdentifier: nil,
        maxTokens: nil,
        additionalArguments: []
    )

    static func `default`(for kind: ServerKind) -> ServerProfile {
        switch kind {
        case .mlxLM: .mlxLM
        case .mlxVLM: .mlxVLM
        case .lookAtMyQuant: .lookAtMyQuant
        case .strata: .strata
        }
    }

    var endpointURL: URL? {
        URL(string: "http://\(host):\(port)")
    }
}

struct ServerConfiguration: Codable, Hashable, Sendable {
    var stopServerOnQuit: Bool
    var pythonEnvironmentPath: String?
    var customModelCachePath: String?
    var manualModels: [ModelDescriptor]
    var removedModelIdentifiers: [String]
    var serverKind: ServerKind
    var profiles: [ServerKind: ServerProfile]

    static let `default` = ServerConfiguration(
        stopServerOnQuit: true,
        pythonEnvironmentPath: nil,
        customModelCachePath: nil,
        manualModels: [],
        removedModelIdentifiers: [],
        serverKind: .mlxLM,
        profiles: [
            .mlxLM: .mlxLM,
            .mlxVLM: .mlxVLM,
            .lookAtMyQuant: .lookAtMyQuant,
            .strata: .strata,
        ]
    )

    var activeProfile: ServerProfile {
        get { profiles[serverKind] ?? .default(for: serverKind) }
        set { profiles[serverKind] = newValue }
    }

    var host: String {
        get { activeProfile.host }
        set { updateActiveProfile { $0.host = newValue } }
    }

    var port: Int {
        get { activeProfile.port }
        set { updateActiveProfile { $0.port = newValue } }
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
        get { activeProfile.apiKey }
        set { updateActiveProfile { $0.apiKey = newValue } }
    }

    var effectiveMemoryMode: MemoryMode {
        activeProfile.effectiveMemoryMode
    }

    var endpointURL: URL? {
        activeProfile.endpointURL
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

    enum CodingKeys: String, CodingKey {
        case host, port, selectedModelIdentifier, maxTokens, additionalArguments
        case stopServerOnQuit, pythonEnvironmentPath, customModelCachePath
        case manualModels, removedModelIdentifiers, serverKind, profiles
    }

    init(
        stopServerOnQuit: Bool,
        pythonEnvironmentPath: String?,
        customModelCachePath: String?,
        manualModels: [ModelDescriptor] = [],
        removedModelIdentifiers: [String] = [],
        serverKind: ServerKind = .mlxLM,
        profiles: [ServerKind: ServerProfile] = [.mlxLM: .mlxLM, .mlxVLM: .mlxVLM, .lookAtMyQuant: .lookAtMyQuant, .strata: .strata]
    ) {
        self.stopServerOnQuit = stopServerOnQuit
        self.pythonEnvironmentPath = pythonEnvironmentPath
        self.customModelCachePath = customModelCachePath
        self.manualModels = manualModels
        self.removedModelIdentifiers = removedModelIdentifiers
        self.serverKind = serverKind
        self.profiles = profiles
        for kind in ServerKind.allCases where self.profiles[kind] == nil {
            self.profiles[kind] = .default(for: kind)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        stopServerOnQuit = try container.decodeIfPresent(Bool.self, forKey: .stopServerOnQuit) ?? true
        pythonEnvironmentPath = try container.decodeIfPresent(String.self, forKey: .pythonEnvironmentPath)
        customModelCachePath = try container.decodeIfPresent(String.self, forKey: .customModelCachePath)
        manualModels = try container.decodeIfPresent([ModelDescriptor].self, forKey: .manualModels) ?? []
        removedModelIdentifiers = try container.decodeIfPresent([String].self, forKey: .removedModelIdentifiers) ?? []
        serverKind = try container.decodeIfPresent(ServerKind.self, forKey: .serverKind) ?? .mlxLM

        var decodedProfiles = try container.decodeIfPresent([ServerKind: ServerProfile].self, forKey: .profiles) ?? [:]
        if decodedProfiles.isEmpty {
            let legacyProfile = ServerProfile(
                host: try container.decodeIfPresent(String.self, forKey: .host) ?? ServerProfile.default(for: serverKind).host,
                port: try container.decodeIfPresent(Int.self, forKey: .port) ?? ServerProfile.default(for: serverKind).port,
                selectedModelIdentifier: try container.decodeIfPresent(String.self, forKey: .selectedModelIdentifier),
                maxTokens: try container.decodeIfPresent(Int.self, forKey: .maxTokens),
                additionalArguments: try container.decodeIfPresent([String].self, forKey: .additionalArguments) ?? []
            )
            decodedProfiles[serverKind] = legacyProfile
        }
        for kind in ServerKind.allCases where decodedProfiles[kind] == nil {
            decodedProfiles[kind] = .default(for: kind)
        }
        profiles = decodedProfiles
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(stopServerOnQuit, forKey: .stopServerOnQuit)
        try container.encodeIfPresent(pythonEnvironmentPath, forKey: .pythonEnvironmentPath)
        try container.encodeIfPresent(customModelCachePath, forKey: .customModelCachePath)
        try container.encode(manualModels, forKey: .manualModels)
        try container.encode(removedModelIdentifiers, forKey: .removedModelIdentifiers)
        try container.encode(serverKind, forKey: .serverKind)
        try container.encode(profiles, forKey: .profiles)

        // Keep legacy flat fields for compatibility with older builds.
        let profile = activeProfile
        try container.encode(profile.host, forKey: .host)
        try container.encode(profile.port, forKey: .port)
        try container.encodeIfPresent(profile.selectedModelIdentifier, forKey: .selectedModelIdentifier)
        try container.encodeIfPresent(profile.maxTokens, forKey: .maxTokens)
        try container.encode(profile.additionalArguments, forKey: .additionalArguments)
    }
}
