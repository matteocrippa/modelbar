import Foundation
import Observation
import OSLog

@MainActor
@Observable
final class AppState {
    var serverState: ServerState = .stopped
    var runtimes: [ServerKind: RuntimeInfo] = [:]
    var models: [ModelDescriptor] = []
    var selectedModelID: UUID?
    var configuration: ServerConfiguration = .default
    var logs: [String] = []
    var pid: Int32?
    var endpoint: URL?
    var lastError: String?
    var showErrorDetail: Bool = false
    var launchAtLogin: Bool = false
    var tokensPerSecond: Double?

    var runtime: RuntimeInfo {
        runtimes[configuration.serverKind] ?? .missing
    }

    func setLaunchAtLogin(_ enabled: Bool) async {
        do {
            try await SettingsStore.shared.setLaunchAtLogin(enabled)
            launchAtLogin = enabled
        } catch {
            logger.error("Failed to set launch at login: \(error.localizedDescription, privacy: .public)")
        }
    }

    func clearLogs() {
        logs.removeAll()
    }
    var isLoadingModels = false
    var installingKinds: Set<ServerKind> = []
    var updatingKinds: Set<ServerKind> = []
    var isCheckingForUpdates = false
    var latestRuntimeVersions: [ServerKind: String] = [:]
    var isDownloadingModel = false
    var downloadProgress: ModelDownloadProgress?
    var modelError: String?
    var hfSearchResults: [HFModelResult] = []
    var isSearchingHF = false
    var hfSearchError: String?

    var metalWorkingSetBytes: Int64 {
        MemoryBudget.workingSetBytes
    }

    func modelFits(bytes: Int64?) -> Bool {
        let budget = MemoryBudget.budgetBytes(for: configuration.activeProfile.effectiveMemoryMode)
        guard let size = bytes, budget > 0 else { return false }
        // Weights plus ~20% headroom for KV cache and activations.
        return size + size / 5 <= budget
    }

    func searchHuggingFace(query: String) async {
        isSearchingHF = true
        hfSearchError = nil
        do {
            hfSearchResults = try await hfSearch.search(
                query: query,
                sources: ServerKind.allHFSearchSources
            )
        } catch {
            hfSearchError = error.localizedDescription
            hfSearchResults = []
        }
        isSearchingHF = false
    }

    @ObservationIgnored private let coordinator = ServerCoordinator()
    @ObservationIgnored private let settingsStore = SettingsStore.shared
    @ObservationIgnored private let discovery = ModelDiscoveryService()
    @ObservationIgnored private let registry = ModelRegistryService()
    @ObservationIgnored private let modelDownloader = ModelDownloadService()
    @ObservationIgnored private let hfSearch = HFModelSearchService()
    @ObservationIgnored private let runtimeUpdateService = RuntimeUpdateService()
    @ObservationIgnored private let logger = Logger(subsystem: "ai.modelbar", category: "AppState")
    @ObservationIgnored private var snapshotTask: Task<Void, Never>?
    @ObservationIgnored private var lastSnapshot: ServerCoordinator.Snapshot?
    @ObservationIgnored private var hasBootstrapped = false

    var selectedModel: ModelDescriptor? {
        models.first { $0.id == selectedModelID }
    }

    func bootstrapIfNeeded() async {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true
        configuration = await settingsStore.load()
        launchAtLogin = await settingsStore.isLaunchAtLogin()
        await refreshRuntimes()
        await refreshModels()
        await restoreSelection()
        startSnapshotPolling()
    }

    func refreshRuntimes() async {
        var updated: [ServerKind: RuntimeInfo] = [:]
        for kind in ServerKind.allCases {
            updated[kind] = await coordinator.probeRuntime(configuredPath: configuration.runtimePath(for: kind), for: kind)
        }
        runtimes = updated
    }

    func refreshRuntime(for kind: ServerKind) async {
        runtimes[kind] = await coordinator.probeRuntime(configuredPath: configuration.runtimePath(for: kind), for: kind)
    }

    func installRuntime(for kind: ServerKind) async {
        guard !installingKinds.contains(kind) else { return }
        installingKinds.insert(kind)
        defer { installingKinds.remove(kind) }
        modelError = nil
        do {
            try await installRuntimePackage(for: kind, upgrading: false)
            await refreshRuntime(for: kind)
            await refreshModels()
        } catch {
            modelError = error.localizedDescription
            logs.append("[\(ISO8601DateFormatter().string(from: Date()))] Install failed: \(error.localizedDescription)")
        }
    }

    func checkForRuntimeUpdates() async {
        guard !isCheckingForUpdates else { return }
        isCheckingForUpdates = true
        defer { isCheckingForUpdates = false }
        await refreshRuntimes()
        let installed = ServerKind.allCases.filter { runtimes[$0]?.isValid(for: $0) == true }
        let service = runtimeUpdateService
        let results = await withTaskGroup(of: (ServerKind, String?).self) { group in
            for kind in installed {
                group.addTask {
                    (kind, await service.latestVersion(for: kind))
                }
            }
            var versions: [(ServerKind, String?)] = []
            for await result in group {
                versions.append(result)
            }
            return versions
        }
        for (kind, latest) in results {
            if let latest {
                latestRuntimeVersions[kind] = latest
            }
        }
    }

    func runtimeUpdateAvailable(for kind: ServerKind) -> Bool {
        guard let latest = latestRuntimeVersions[kind],
              let current = runtimes[kind]?.installedVersion(for: kind) else { return false }
        return VersionComparator.isNewer(latest, than: current)
    }

    func latestRuntimeVersion(for kind: ServerKind) -> String? {
        latestRuntimeVersions[kind]
    }

    func updateRuntime(for kind: ServerKind) async {
        guard !updatingKinds.contains(kind), !installingKinds.contains(kind) else { return }
        updatingKinds.insert(kind)
        defer { updatingKinds.remove(kind) }
        modelError = nil
        do {
            try await installRuntimePackage(for: kind, upgrading: true)
            await refreshRuntime(for: kind)
            await checkForRuntimeUpdates()
        } catch {
            modelError = error.localizedDescription
            logs.append("[\(ISO8601DateFormatter().string(from: Date()))] Update failed: \(error.localizedDescription)")
        }
    }

    private func installRuntimePackage(for kind: ServerKind, upgrading: Bool) async throws {
        switch kind {
        case .mlxLM, .mlxVLM:
            guard let uv = Self.findExecutable("uv") else {
                throw NSError(domain: "ModelBar", code: 1, userInfo: [NSLocalizedDescriptionKey: "uv is not installed. Install uv (https://docs.astral.sh/uv/) then retry, or set a Python environment path manually."])
            }
            let package = kind == .mlxLM ? "mlx-lm" : "mlx-vlm"
            var arguments = ["tool", "install"]
            if upgrading { arguments.append("-U") }
            arguments.append(package)
            try await runInstallProcess(executable: URL(fileURLWithPath: uv), arguments: arguments)
        case .lookAtMyQuant:
            guard let uv = Self.findExecutable("uv") else {
                throw NSError(domain: "ModelBar", code: 1, userInfo: [NSLocalizedDescriptionKey: "uv is not installed. Install uv (https://docs.astral.sh/uv/) then retry."])
            }
            var arguments = ["tool", "install"]
            if upgrading { arguments.append("-U") }
            arguments.append("lookatmyquant")
            try await runInstallProcess(executable: URL(fileURLWithPath: uv), arguments: arguments)
        case .strata:
            let tmpScript = FileManager.default.temporaryDirectory.appendingPathComponent("strata-install.sh")
            try await runInstallProcess(executable: URL(fileURLWithPath: "/usr/bin/curl"), arguments: ["-fsSL", "--connect-timeout", "15", "--max-time", "120", "https://github.com/Niko1221/Strata/releases/latest/download/install.sh", "-o", tmpScript.path])
            try await runInstallProcess(executable: URL(fileURLWithPath: "/bin/sh"), arguments: [tmpScript.path])
        }
    }

    private func runInstallProcess(executable: URL, arguments: [String]) async throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        if let binDir = Self.findExecutable("uv").map({ URL(fileURLWithPath: $0).deletingLastPathComponent().path }) {
            let existing = env["PATH"] ?? ""
            env["PATH"] = "\(binDir):\(existing)"
        }
        process.environment = env
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in cont.resume() }
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let outText = String(data: outData, encoding: .utf8) ?? ""
        let errText = String(data: errData, encoding: .utf8) ?? ""
        for line in outText.split(whereSeparator: \.isNewline) where !line.isEmpty {
            logs.append("[\(ISO8601DateFormatter().string(from: Date()))] \(line)")
        }
        for line in errText.split(whereSeparator: \.isNewline) where !line.isEmpty {
            logs.append("[\(ISO8601DateFormatter().string(from: Date()))] \(line)")
        }
        if process.terminationStatus != 0 {
            let msg = errText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "ModelBar", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: msg.isEmpty ? "Install failed (exit \(process.terminationStatus))" : msg])
        }
    }

    private static func findExecutable(_ name: String) -> String? {
        let fm = FileManager.default
        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for component in pathEnv.split(separator: ":") {
            let url = URL(fileURLWithPath: String(component)).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: url.path) { return url.path }
        }
        let common = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)",
            "\(NSHomeDirectory())/.local/bin/\(name)",
            "\(NSHomeDirectory())/.cargo/bin/\(name)",
        ]
        for path in common {
            if fm.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    func refreshModels() async {
        isLoadingModels = true
        let discovered = await discovery.discoverAllModels(customCachePath: configuration.customModelCachePath)
            .filter { !configuration.removedModelIdentifiers.contains($0.identifier.lowercased()) }
        await registry.updateDiscovered(discovered)
        await registry.setManualModels(configuration.manualModels)
        models = await registry.allModels()
        isLoadingModels = false
    }

    func addManualModel(name: String, identifier: String, localPath: String?) async {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedID = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return }
        let pathURL = (localPath?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        let descriptor = await registry.addManualModel(name: trimmedName.isEmpty ? trimmedID : trimmedName, identifier: trimmedID, localPath: pathURL)
        configuration.manualModels.removeAll { $0.identifier.lowercased() == descriptor.identifier.lowercased() }
        configuration.manualModels.append(descriptor)
        models = await registry.allModels()
        if selectedModelID == nil {
            selectedModelID = models.first(where: { $0.identifier == trimmedID })?.id
        }
        await persistConfiguration()
    }

    func removeModel(_ model: ModelDescriptor) async {
        if model.source == .manual {
            await registry.removeModel(id: model.id)
            configuration.manualModels.removeAll { $0.id == model.id || $0.identifier.lowercased() == model.identifier.lowercased() }
            models = await registry.allModels()
        } else {
            configuration.removedModelIdentifiers.append(model.identifier.lowercased())
            models.removeAll { $0.id == model.id || $0.identifier.lowercased() == model.identifier.lowercased() }
        }
        if selectedModelID == model.id {
            selectedModelID = models.first?.id
            configuration.selectedModelIdentifier = selectedModel?.identifier
        }
        await persistConfiguration()
    }

    func selectModel(_ model: ModelDescriptor) async {
        selectedModelID = model.id
        await autoSelectRuntimeKind(for: model)
        configuration.selectedModelIdentifier = model.identifier
        await persistConfiguration()
    }

    /// Switches the active runtime to whichever server can serve the model:
    /// LookAtMyQuant and Strata are tagged by discovery, standard MLX models
    /// resolve to mlx-vlm or mlx-lm from their modality. Manual models with
    /// unknown runtime keep the current selection.
    private func autoSelectRuntimeKind(for model: ModelDescriptor) async {
        guard let target = ServerKind.resolvedRuntime(for: model),
              target != configuration.serverKind else { return }
        configuration.serverKind = target
    }

    func downloadModel(identifier: String, variantFiles: [String] = []) async {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isDownloadingModel else { return }
        isDownloadingModel = true
        downloadProgress = nil
        modelError = nil
        defer {
            isDownloadingModel = false
            downloadProgress = nil
        }
        do {
            // Strata repos download variant-by-variant through the Hub API, so
            // don't let an unrelated Python runtime take over snapshot_download.
            let downloadKind: ServerKind = trimmed.lowercased().contains("strata") ? .strata : configuration.serverKind
            await refreshRuntime(for: downloadKind)
            let downloadRuntime = downloadKind == .strata ? RuntimeInfo.missing : (runtimes[downloadKind] ?? .missing)
            _ = try await modelDownloader.downloadModel(identifier: trimmed, variantFiles: variantFiles, runtime: downloadRuntime) { [weak self] progress in
                Task { @MainActor in
                    self?.downloadProgress = progress
                }
            }
            await refreshModels()
            if let downloaded = models.first(where: { $0.identifier.lowercased() == trimmed.lowercased() }) {
                await selectModel(downloaded)
                if configuration.serverKind == .strata, let path = downloaded.localPath {
                    await fetchStrataCompanions(in: path)
                }
            }
        } catch {
            modelError = error.localizedDescription
        }
    }

    /// Strata models need companion files (PLE, picture reader, draft layer)
    /// alongside the main weights. Strata itself knows which ones a build
    /// requires, so its downloader fetches them into the same folder.
    /// `downloads add` only enqueues, so the worker is run right after.
    private func fetchStrataCompanions(in folder: URL) async {
        guard let strata = Self.findExecutable("strata") else { return }
        let ownerPID = String(ProcessInfo.processInfo.processIdentifier)
        downloadProgress = ModelDownloadProgress(fractionCompleted: nil, message: "Fetching Strata companion files…")
        do {
            try await runInstallProcess(
                executable: URL(fileURLWithPath: strata),
                arguments: [
                    "downloads", "add", folder.path,
                    "--dest", folder.path,
                    "--optional",
                    "--owner-pid", ownerPID,
                ]
            )
            try await runInstallProcess(
                executable: URL(fileURLWithPath: strata),
                arguments: ["downloads", "worker", "--owner-pid", ownerPID]
            )
            await refreshModels()
        } catch {
            // The main weights are already on disk; surface why companions failed.
            modelError = "Model downloaded, but Strata companion files failed: \(error.localizedDescription)"
        }
    }

    func removeCachedModel(_ model: ModelDescriptor) async {
        do {
            let kind = ServerKind.resolvedRuntime(for: model) ?? configuration.serverKind
            await refreshRuntime(for: kind)
            let removeRuntime = kind == .strata ? nil : runtimes[kind]
            _ = try await modelDownloader.removeCachedModel(
                identifier: model.identifier,
                runtime: removeRuntime,
                customCachePath: configuration.customModelCachePath
            )
            configuration.removedModelIdentifiers.removeAll { $0 == model.identifier.lowercased() }
            models.removeAll { $0.id == model.id || $0.identifier.lowercased() == model.identifier.lowercased() }
            if selectedModelID == model.id {
                selectedModelID = models.first?.id
            }
            await persistConfiguration()
            await refreshModels()
        } catch {
            modelError = error.localizedDescription
        }
    }

    func startServer() async {
        guard let model = selectedModel else {
            lastError = "Select a model before starting the server"
            serverState = .error(lastError ?? "No model selected")
            return
        }
        if let warning = memoryWarning(for: model) {
            logger.warning("\(warning, privacy: .public)")
        }
        await autoSelectRuntimeKind(for: model)
        configuration.selectedModelIdentifier = model.identifier
        await persistConfiguration()
        let snapshot = await coordinator.start(configuration: configuration, model: model)
        apply(snapshot)
        startSnapshotPolling()
    }

    private func memoryWarning(for model: ModelDescriptor) -> String? {
        let mode = configuration.activeProfile.effectiveMemoryMode
        let budget = MemoryBudget.budgetBytes(for: mode)
        guard let size = model.sizeBytes, size > 0, budget > 0 else { return nil }
        let needed = size + size / 5
        guard needed > budget else { return nil }
        return "\(model.name) is \(ByteCountFormatter.string(fromByteCount: size, countStyle: .memory)) but the \(mode.displayName) memory budget is \(ByteCountFormatter.string(fromByteCount: budget, countStyle: .memory)). It may fail to load; consider a smaller model, Max memory, or quantized KV cache."
    }

    func stopServer() async {
        let snapshot = await coordinator.stop(reason: "Stop requested by user")
        apply(snapshot)
        if configuration.serverKind == .strata {
            await stopStrataServer()
        }
    }

    func restartServer() async {
        guard let model = selectedModel else { return }
        configuration.selectedModelIdentifier = model.identifier
        await persistConfiguration()
        let snapshot = await coordinator.restart(configuration: configuration, model: model)
        apply(snapshot)
        startSnapshotPolling()
    }

    func saveConfiguration() async {
        await persistConfiguration()
    }

    func shutdownIfNeeded() async {
        if configuration.stopServerOnQuit {
            // Stop Strata first: the launcher owns the real server, and a
            // stop during model load needs a retry to land.
            if configuration.serverKind == .strata {
                await stopStrataServer()
            }
            _ = await coordinator.stop(reason: "App quitting")
        }
    }

    /// Strata's launcher spawns detached engine/server children, so killing
    /// the launcher is not enough; its own stop command is required. Retries
    /// because a stop sent while the model is still loading can be lost.
    private func stopStrataServer() async {
        guard let strata = Self.findExecutable("strata") else { return }
        let binary = URL(fileURLWithPath: strata)
        for _ in 0..<3 {
            do {
                try await runInstallProcess(executable: binary, arguments: ["launch", "--stop"])
            } catch {
                return
            }
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                return
            }
            do {
                let status = try await runCapturingProcess(executable: binary, arguments: ["launch", "--status"])
                if status.contains("Nothing") { return }
            } catch {
                return
            }
        }
    }

    private func runCapturingProcess(executable: URL, arguments: [String]) async throws -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in cont.resume() }
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func persistConfiguration() async {
        do {
            try await settingsStore.save(configuration)
        } catch {
            logger.error("Failed to save config: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func restoreSelection() async {
        let storedCandidates: [String?] = [configuration.selectedModelIdentifier]
            + ServerKind.allCases.map { configuration.profiles[$0]?.selectedModelIdentifier }
        let restored = storedCandidates.lazy.compactMap { candidate -> ModelDescriptor? in
            guard let candidate else { return nil }
            return self.models.first { $0.identifier == candidate }
        }.first
        let model = restored ?? models.first
        selectedModelID = model?.id
        if let model {
            await autoSelectRuntimeKind(for: model)
            configuration.selectedModelIdentifier = model.identifier
        }
    }

    private func startSnapshotPolling() {
        snapshotTask?.cancel()
        snapshotTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let snapshot = await self.coordinator.snapshot()
                await MainActor.run {
                    guard snapshot != self.lastSnapshot else { return }
                    self.lastSnapshot = snapshot
                    self.apply(snapshot)
                }
                if case .stopped = snapshot.state { break }
                if case .error = snapshot.state { break }
                try? await Task.sleep(for: .milliseconds(700))
            }
        }
    }

    private func apply(_ snapshot: ServerCoordinator.Snapshot) {
        serverState = snapshot.state
        pid = snapshot.pid
        endpoint = snapshot.endpoint
        lastError = snapshot.lastError
        logs = snapshot.logs
        runtimes[snapshot.kind] = snapshot.runtime
        tokensPerSecond = snapshot.tokensPerSecond
        if let id = snapshot.selectedModelIdentifier,
           let model = models.first(where: { $0.identifier == id }) {
            selectedModelID = model.id
        }
    }
}
