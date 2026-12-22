import Darwin
import Foundation
import OSLog

actor ServerCoordinator {
    struct Snapshot: Sendable, Equatable {
        var state: ServerState
        var pid: Int32?
        var endpoint: URL?
        var selectedModelIdentifier: String?
        var lastError: String?
        var logs: [String]
        var runtime: RuntimeInfo
        var tokensPerSecond: Double?
        var kind: ServerKind
    }

    private let logger = Logger(subsystem: "ai.modelbar", category: "ServerCoordinator")
    private let supervisor = ProcessSupervisor()
    private let healthChecker = HealthChecker()
    private let runtimeService = PythonEnvironmentService()
    private let gateway = LocalGateway()

    private var state: ServerState = .stopped
    private var pid: Int32?
    private var endpoint: URL?
    private var selectedModelIdentifier: String?
    private var lastError: String?
    private var logs: [String] = []
    private var runtime: RuntimeInfo = .missing
    private var launchedKind: ServerKind = .mlxLM
    private var tokensPerSecond: Double?
    private var eventTask: Task<Void, Never>?
    private var readinessTask: Task<Void, Never>?

    private let maxLogLines = 400

    func snapshot() -> Snapshot {
        Snapshot(
            state: state,
            pid: pid,
            endpoint: endpoint,
            selectedModelIdentifier: selectedModelIdentifier,
            lastError: lastError,
            logs: logs,
            runtime: runtime,
            tokensPerSecond: tokensPerSecond,
            kind: launchedKind
        )
    }

    /// Discovers a runtime without changing the coordinator's active runtime
    /// (used to show the status of every runtime in Settings).
    func probeRuntime(configuredPath: String?, for kind: ServerKind) async -> RuntimeInfo {
        await runtimeService.discoverRuntime(configuredPath: configuredPath, for: kind)
    }

    func start(configuration: ServerConfiguration, model: ModelDescriptor) async -> Snapshot {
        guard !state.isActive else {
            appendLog("Start ignored: server is \(state.displayName.lowercased())")
            return snapshot()
        }

        let runtimeInfo = await runtimeService.discoverRuntime(configuredPath: configuration.activeProfile.runtimePath, for: configuration.serverKind)
        runtime = runtimeInfo
        let serverKind = configuration.serverKind
        launchedKind = serverKind
        guard let executable = runtimeInfo.executable(for: serverKind) else {
            let message = runtimeInfo.statusMessage(for: serverKind)
            state = .error(message)
            lastError = message
            appendLog("Runtime validation failed: \(message)")
            return snapshot()
        }

        let endpointURL = configuration.endpointURL
        endpoint = endpointURL
        selectedModelIdentifier = model.identifier
        lastError = nil
        tokensPerSecond = nil
        state = .starting
        appendLog("Starting \(serverKind.executableName) for \(model.identifier)")

        let apiKey = Self.effectiveAPIKey(for: configuration)
        do {
            if serverKind == .strata {
                await stopLeftoverStrataServer(executable: executable, port: configuration.port)
            }
            try await resolvePortConflictIfNeeded(port: configuration.port)
            let boundGatewayPort = try gateway.start(host: configuration.host, port: configuration.port, apiKey: apiKey)
            if boundGatewayPort != configuration.port {
                endpoint = URL(string: "http://\(configuration.host):\(boundGatewayPort)")
            }
            guard let backendPort = Self.allocateLoopbackPort() else {
                throw NSError(domain: "ModelBar", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not allocate a local port for the model server"])
            }
            appendLog("Gateway \(endpoint?.absoluteString ?? "unknown") → backend 127.0.0.1:\(backendPort)")

            let arguments = Self.serverArguments(
                configuration: configuration,
                model: model,
                backendHost: "127.0.0.1",
                backendPort: backendPort
            )
            let launch: MLXLaunch.Spec
            if serverKind == .lookAtMyQuant {
                launch = MLXLaunch.resolve(
                    executable: executable,
                    arguments: arguments,
                    moduleName: "runtime_mlx.cli",
                    pythonPath: runtimeInfo.pythonPath,
                    memoryMode: configuration.effectiveMemoryMode
                )
            } else if serverKind.isMLX {
                launch = MLXLaunch.resolve(
                    executable: executable,
                    arguments: arguments,
                    moduleName: serverKind.executableName,
                    pythonPath: runtimeInfo.pythonPath,
                    memoryMode: configuration.effectiveMemoryMode
                )
            } else {
                launch = MLXLaunch.Spec(executable: executable, arguments: arguments)
            }
            var env = await runtimeService.processEnvironment(for: runtimeInfo.environmentPath)
            env.merge(Self.apiKeyEnvironment(for: configuration)) { _, new in new }
            if launch.executable != executable {
                let budget = MemoryBudget.budgetBytes(for: configuration.effectiveMemoryMode)
                env[MLXLaunch.budgetEnvironmentKey] = String(budget)
                appendLog("Memory budget: \(ByteCountFormatter.string(fromByteCount: budget, countStyle: .memory)) of \(ByteCountFormatter.string(fromByteCount: MemoryBudget.workingSetBytes, countStyle: .memory)) GPU working set")
            }

            let stream = try await supervisor.start(executableURL: launch.executable, arguments: launch.arguments, environment: env)
            pid = await supervisor.currentPID()
            gateway.setTarget(LocalGateway.Target(host: "127.0.0.1", port: backendPort))
            startEventPump(stream: stream)
            startReadinessCheck(baseURL: URL(string: "http://127.0.0.1:\(backendPort)"), apiKey: apiKey)
        } catch {
            gateway.setTarget(nil)
            gateway.stop()
            state = .error(error.localizedDescription)
            lastError = error.localizedDescription
            pid = nil
            appendLog("Failed to start server: \(error.localizedDescription)")
        }

        return snapshot()
    }

    func stop(reason: String = "Stop requested") async -> Snapshot {
        guard state.isActive || pid != nil else {
            gateway.setTarget(nil)
            gateway.stop()
            state = .stopped
            return snapshot()
        }
        state = .stopping
        appendLog(reason)
        readinessTask?.cancel()
        readinessTask = nil
        await supervisor.stop()
        eventTask?.cancel()
        eventTask = nil
        gateway.setTarget(nil)
        gateway.stop()
        pid = nil
        tokensPerSecond = nil
        state = .stopped
        return snapshot()
    }

    func restart(configuration: ServerConfiguration, model: ModelDescriptor) async -> Snapshot {
        _ = await stop(reason: "Restart requested")
        return await start(configuration: configuration, model: model)
    }

    /// The extra Strata `--set` pair that asks its engine to keep memory free.
    static let strataBalancedSetting = ["--set", "STRATA_METAL_LEAVE_SHARE=0.25"]

    static func serverArguments(
        configuration: ServerConfiguration,
        model: ModelDescriptor,
        backendHost: String = "127.0.0.1",
        backendPort: Int? = nil
    ) -> [String] {
        let port = backendPort ?? configuration.port
        var args: [String]
        switch configuration.serverKind {
        case .mlxLM, .mlxVLM:
            args = [
                "--model", model.identifier,
                "--host", backendHost,
                "--port", String(port),
            ]
            if let maxTokens = configuration.maxTokens {
                args += ["--max-tokens", String(maxTokens)]
            }
        case .lookAtMyQuant:
            args = [
                "serve", model.localPath?.path ?? model.identifier,
                "--host", backendHost,
                "--port", String(port),
            ]
            if let maxTokens = configuration.maxTokens {
                args += ["--max-tokens", String(maxTokens)]
            }
        case .strata:
            // `strata serve` needs a profile JSON, so a downloaded model is
            // launched through `strata launch --model-path`, which accepts a
            // folder of shards or a single .strata/.gguf file. Access is left
            // to Strata's own default (this computer only).
            args = [
                "launch",
                "--model-path", model.localPath?.path ?? model.identifier,
                "--port", String(port),
                "--no-tui",
                "--yes",
            ]
            if configuration.effectiveMemoryMode == .balanced {
                args += strataBalancedSetting
            }
        }
        let (sanitized, _) = ServerConfiguration.sanitizedAdditionalArguments(configuration.additionalArguments, for: configuration.serverKind)
        args += sanitized
        return args
    }

    /// The shared gateway key, if configured. Every runtime is protected by
    /// the gateway; backends that support env keys get the same value.
    static func effectiveAPIKey(for configuration: ServerConfiguration) -> String? {
        let key = configuration.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return key.isEmpty ? nil : key
    }

    /// Environment overrides needed to make the runtime enforce the key.
    static func apiKeyEnvironment(for configuration: ServerConfiguration) -> [String: String] {
        guard let key = effectiveAPIKey(for: configuration) else { return [:] }
        switch configuration.serverKind {
        case .mlxVLM:
            return ["MLX_VLM_SERVER_API_KEY": key]
        case .lookAtMyQuant:
            return ["LAMQ_API_KEY": key]
        case .mlxLM, .strata:
            return [:]
        }
    }

    private func startEventPump(stream: AsyncStream<ProcessEvent>) {
        eventTask?.cancel()
        eventTask = Task { [weak self] in
            guard let self else { return }
            for await event in stream {
                await self.handle(event)
            }
        }
    }

    private func startReadinessCheck(baseURL: URL?, apiKey: String?) {
        readinessTask?.cancel()
        guard let baseURL else { return }
        // Local models can take minutes to load (Strata especially, when the
        // GPU is already full), so give the server a generous window.
        let timeout: Duration = .seconds(600)
        readinessTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.healthChecker.waitUntilReady(baseURL: baseURL, apiKey: apiKey, timeout: timeout)
                await self.markReady()
            } catch is CancellationError {
                // Ignore cancellation; stop/restart handles state.
            } catch {
                await self.markStartupFailure(error.localizedDescription)
            }
        }
    }

    private func handle(_ event: ProcessEvent) async {
        switch event {
        case .started(let newPID):
            pid = newPID
            appendLog("Process started (pid \(newPID))")
        case .stdout(let text):
            appendOutput(text, prefix: "stdout")
        case .stderr(let text):
            appendOutput(text, prefix: "stderr")
        case .terminated(let status, let reason):
            let reasonText = reason == .exit ? "exit" : "signal"
            appendLog("Process terminated (\(reasonText), status \(status))")
            if state == .stopping {
                readinessTask?.cancel()
                readinessTask = nil
                pid = nil
                state = .stopped
            } else if launchedKind == .strata, reason == .exit, status == 0 {
                // The Strata launcher hands off to a detached server and
                // exits cleanly; the server keeps serving on the port.
                pid = nil
                if state == .starting {
                    appendLog("Strata launcher exited; waiting for the server to answer")
                }
            } else if state == .starting || state == .running {
                readinessTask?.cancel()
                readinessTask = nil
                pid = nil
                gateway.setTarget(nil)
                gateway.stop()
                let reason = recentProcessError() ?? "Server exited unexpectedly (\(reasonText) \(status))"
                lastError = reason
                state = .error(reason)
            } else if case .error = state {
                // Keep existing error.
            } else {
                pid = nil
                gateway.setTarget(nil)
                gateway.stop()
                state = .stopped
            }
        }
    }

    /// The last meaningful stderr line, so a crash during startup shows the
    /// engine's own reason instead of only its exit code.
    private func recentProcessError() -> String? {
        for line in logs.reversed() {
            guard line.contains("[stderr]") else { continue }
            let text = line
                .components(separatedBy: "] ")
                .dropFirst()
                .joined(separator: "] ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                return text
            }
        }
        return nil
    }

    private func markReady() async {
        guard state == .starting else { return }
        state = .running
        lastError = nil
        appendLog("Server is ready at \(endpoint?.absoluteString ?? "unknown endpoint")")
    }

    private func markStartupFailure(_ message: String) async {
        guard state == .starting else { return }
        lastError = message
        state = .error(message)
        appendLog("Startup failed: \(message)")
        await supervisor.stop(graceTimeout: .seconds(2))
        pid = nil
        gateway.setTarget(nil)
        gateway.stop()
    }

    private static func allocateLoopbackPort() -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { return nil }

        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                getsockname(fd, sockaddrPointer, &length)
            }
        }
        guard named == 0 else { return nil }
        return Int(UInt16(bigEndian: local.sin_port))
    }

    private func appendOutput(_ text: String, prefix: String) {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        for line in lines where !line.isEmpty {
            appendLog("[\(prefix)] \(line)")
            if let rate = TokenRateParser.parse(line: line) {
                tokensPerSecond = rate
            }
        }
    }

    private func appendLog(_ line: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        logs.append("[\(timestamp)] \(line)")
        if logs.count > maxLogLines {
            logs.removeFirst(logs.count - maxLogLines)
        }
        logger.debug("\(line, privacy: .public)")
    }

    private func resolvePortConflictIfNeeded(port: Int) async throws {
        let resolver = PortConflictResolver(
            supervisedPID: { [supervisor] in await supervisor.currentPID() }
        )
        do {
            try await resolver.resolve(port: port) { [weak self] line in
                Task { await self?.appendLog(line) }
            }
        } catch let error as PortConflictResolver.PortConflictError {
            throw error
        }
    }

    /// A Strata server outlives its launcher, so a leftover one from an
    /// earlier run holds the port. Strata owns its lifecycle: ask it to stop
    /// before treating the listener as a foreign process.
    private func stopLeftoverStrataServer(executable: URL, port: Int) async {
        let resolver = PortConflictResolver()
        let pids = await resolver.listeningPIDs(on: port)
        guard !pids.isEmpty else { return }
        var isStrata = false
        for pid in pids {
            guard let command = await resolver.commandLine(for: pid) else { continue }
            if PortConflictResolver.isStrataServerCommand(command) {
                isStrata = true
                break
            }
        }
        guard isStrata else { return }
        appendLog("Port \(port) is held by a leftover Strata server; stopping it")
        let process = Process()
        process.executableURL = executable
        process.arguments = ["launch", "--stop"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            appendLog("Could not run strata launch --stop: \(error.localizedDescription)")
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in continuation.resume() }
        }
        for _ in 0..<20 {
            if await resolver.listeningPIDs(on: port).isEmpty {
                appendLog("Strata server stopped; port \(port) released")
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}
