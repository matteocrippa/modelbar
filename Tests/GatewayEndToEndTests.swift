import XCTest
@testable import ModelBar

/// End-to-end check of the shared gateway across two different runtimes:
/// streams SSE chat through it, then swaps the backend behind the same URL/key.
///
/// Env:
/// - MODELBAR_E2E=1 enables it (loads real models).
/// - MODELBAR_E2E_LOOKATMYQUANT_MODEL points at a LookAtMyQuant model snapshot folder.
/// - MODELBAR_E2E_MLX_MODEL points at a standard MLX model snapshot folder.
final class GatewayEndToEndTests: XCTestCase {
    func testStreamsAndSwitchesRuntimeBehindSameGatewayURL() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MODELBAR_E2E"] == "1")
        guard let laqPath = ProcessInfo.processInfo.environment["MODELBAR_E2E_LOOKATMYQUANT_MODEL"],
              !laqPath.isEmpty,
              let mlxPath = ProcessInfo.processInfo.environment["MODELBAR_E2E_MLX_MODEL"],
              !mlxPath.isEmpty else {
            throw XCTSkip("E2E model paths are not set")
        }
        let laqSnapshot = URL(fileURLWithPath: laqPath)
        let mlxSnapshot = URL(fileURLWithPath: mlxPath)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: laqSnapshot.path), "LookAtMyQuant model missing")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: mlxSnapshot.path), "MLX model missing")

        let laqModel = try await discoverModel(
            snapshot: laqSnapshot,
            kind: .lookAtMyQuant,
            identifier: "shinmegamiboson/Qwen3.5-4B-LookAtMyQuant-1.2GB"
        )
        let mlxModel = try await discoverModel(
            snapshot: mlxSnapshot,
            kind: .mlxLM,
            identifier: "mlx-community/Qwen2.5-0.5B-Instruct-4bit"
        )

        let port = Self.freePort()
        let key = "gateway_e2e_key"
        let gatewayURL = URL(string: "http://127.0.0.1:\(port)")!

        var laqConfig = ServerConfiguration.default
        laqConfig.serverKind = .lookAtMyQuant
        laqConfig.port = port
        laqConfig.apiKey = key

        let coordinator = ServerCoordinator()
        addTeardownBlock { @Sendable in
            _ = await coordinator.stop(reason: "E2E teardown")
        }

        _ = await coordinator.start(configuration: laqConfig, model: laqModel)
        let laqReady = await waitUntilRunning(coordinator)
        XCTAssertEqual(
            laqReady.state,
            .running,
            "LookAtMyQuant backend never became ready.\nLog: \(laqReady.logs.suffix(40).joined(separator: "\n"))"
        )
        XCTAssertEqual(laqReady.endpoint, gatewayURL)
        let laqBackendLine = laqReady.logs.first { $0.contains("→ backend 127.0.0.1:") }
        XCTAssertNotNil(laqBackendLine)
        XCTAssertFalse(laqBackendLine?.contains("→ backend 127.0.0.1:\(port)") ?? true)

        let laqStream = try await streamChat(base: gatewayURL, apiKey: key, header: "Authorization", value: "Bearer \(key)")
        XCTAssertEqual(laqStream.status, 200)
        XCTAssertGreaterThan(laqStream.lines.count, 2)
        XCTAssertTrue(laqStream.lines.contains { $0.contains("[DONE]") }, "LookAtMyQuant SSE did not finish: \(laqStream.lines)")

        _ = await coordinator.stop(reason: "Switch runtime")
        let stopped = await coordinator.snapshot()
        XCTAssertEqual(stopped.state, .stopped)

        var mlxConfig = ServerConfiguration.default
        mlxConfig.serverKind = .mlxLM
        mlxConfig.port = port
        mlxConfig.apiKey = key

        _ = await coordinator.start(configuration: mlxConfig, model: mlxModel)
        let mlxReady = await waitUntilRunning(coordinator)
        XCTAssertEqual(
            mlxReady.state,
            .running,
            "MLX backend never became ready.\nLog: \(mlxReady.logs.suffix(40).joined(separator: "\n"))"
        )
        XCTAssertEqual(mlxReady.endpoint, gatewayURL)
        let mlxBackendLine = mlxReady.logs.first { $0.contains("→ backend 127.0.0.1:") }
        XCTAssertNotNil(mlxBackendLine)
        XCTAssertFalse(mlxBackendLine?.contains("→ backend 127.0.0.1:\(port)") ?? true)

        let mlxStream = try await streamChat(base: gatewayURL, apiKey: key, header: "x-api-key", value: key)
        XCTAssertEqual(mlxStream.status, 200)
        XCTAssertGreaterThan(mlxStream.lines.count, 2)
        XCTAssertTrue(mlxStream.lines.contains { $0.contains("[DONE]") }, "MLX SSE did not finish: \(mlxStream.lines)")
    }

    private func discoverModel(snapshot: URL, kind: ServerKind, identifier: String) async throws -> ModelDescriptor {
        let hub = snapshot
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let models = await ModelDiscoveryService().discoverModels(customCachePath: hub.path, kind: kind)
        return try XCTUnwrap(models.first { $0.identifier == identifier }, "\(identifier) was not discovered")
    }

    private func waitUntilRunning(_ coordinator: ServerCoordinator) async -> ServerCoordinator.Snapshot {
        var snapshot = await coordinator.snapshot()
        for _ in 0..<120 {
            if snapshot.state == .running { return snapshot }
            if case .error = snapshot.state { return snapshot }
            try? await Task.sleep(for: .seconds(1))
            snapshot = await coordinator.snapshot()
        }
        return snapshot
    }

    private func streamChat(base: URL, apiKey: String, header: String, value: String) async throws -> (status: Int?, lines: [String]) {
        var request = URLRequest(url: base.appendingPathComponent("v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(value, forHTTPHeaderField: header)
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "messages": [["role": "user", "content": "Count from one to five."]],
            "max_tokens": 24,
            "stream": true,
        ])
        request.timeoutInterval = 120
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        var lines: [String] = []
        for try await line in bytes.lines where line.hasPrefix("data:") {
            lines.append(line)
        }
        return ((response as? HTTPURLResponse)?.statusCode, lines)
    }

    private static func freePort() -> Int {
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(socketFD) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                _ = Darwin.bind(socketFD, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                _ = getsockname(socketFD, sockaddrPointer, &length)
            }
        }
        return Int(UInt16(bigEndian: address.sin_port))
    }
}
