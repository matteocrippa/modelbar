import XCTest
@testable import ModelBar

/// End-to-end check of LookAtMyQuant discovery and the real Start flow.
/// Needs the LookAtMyQuant runtime (`lamq`) and a downloaded model folder.
///
/// Env:
/// - MODELBAR_E2E=1 enables it (loads a real model).
/// - MODELBAR_E2E_LOOKATMYQUANT_MODEL points at a model snapshot folder inside the HF cache.
final class LookAtMyQuantEndToEndTests: XCTestCase {
    func testSearchesLookAtMyQuantSourcesAndGroupsPackedWeights() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MODELBAR_E2E"] == "1")

        let results = try await HFModelSearchService().search(
            query: "Qwen3.5-4B-LookAtMyQuant-1.2GB",
            sources: ServerKind.mlxLM.defaultHFSearchSources
        )
        let repoID = "shinmegamiboson/Qwen3.5-4B-LookAtMyQuant-1.2GB"
        let result = try XCTUnwrap(results.first { $0.repoID == repoID })
        XCTAssertEqual(result.variants.count, 1)
        XCTAssertGreaterThan(result.variants.first?.sizeBytes ?? 0, 1_000_000_000)
        XCTAssertEqual(Set(results.map(\.repoID)).count, results.count)
    }

    func testDiscoversAndServesRealLookAtMyQuantModel() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MODELBAR_E2E"] == "1")
        guard let modelPath = ProcessInfo.processInfo.environment["MODELBAR_E2E_LOOKATMYQUANT_MODEL"],
              !modelPath.isEmpty else {
            throw XCTSkip("MODELBAR_E2E_LOOKATMYQUANT_MODEL is not set")
        }
        let snapshot = URL(fileURLWithPath: modelPath)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: snapshot.path), "E2E model not found at \(snapshot.path)")

        let runtime = await PythonEnvironmentService().discoverRuntime(configuredPath: nil, for: .lookAtMyQuant)
        try XCTSkipUnless(runtime.isValid(for: .lookAtMyQuant), "LookAtMyQuant runtime is not installed")

        let hub = snapshot
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let discovered = await ModelDiscoveryService().discoverModels(customCachePath: hub.path, kind: .lookAtMyQuant)
        let model = try XCTUnwrap(discovered.first { $0.localPath?.standardizedFileURL.path == snapshot.standardizedFileURL.path })
        XCTAssertEqual(model.runtimeKind, .lookAtMyQuant)
        XCTAssertGreaterThan(model.sizeBytes ?? 0, 100_000_000)

        let port = Self.freePort()
        var configuration = ServerConfiguration.default
        configuration.serverKind = .lookAtMyQuant
        configuration.port = port
        configuration.apiKey = "modelbar_e2e_key"
        configuration.updateProfile(for: .lookAtMyQuant) {
            $0.memoryMode = .balanced
        }

        let coordinator = ServerCoordinator()
        addTeardownBlock { @Sendable in
            _ = await coordinator.stop(reason: "E2E teardown")
        }

        let started = await coordinator.start(configuration: configuration, model: model)
        if case .error(let message) = started.state {
            XCTFail("Start failed: \(message)\nLog: \(started.logs.suffix(40).joined(separator: "\n"))")
            return
        }

        var final = started
        for _ in 0..<120 {
            final = await coordinator.snapshot()
            if final.state == .running { break }
            if case .error = final.state { break }
            try await Task.sleep(for: .seconds(1))
        }
        if case .error(let message) = final.state {
            XCTFail("Server reported an error: \(message)\nLog: \(final.logs.suffix(40).joined(separator: "\n"))")
            return
        }
        XCTAssertEqual(
            final.state,
            .running,
            "Server never became ready.\nLog: \(final.logs.suffix(40).joined(separator: "\n"))"
        )

        let base = URL(string: "http://127.0.0.1:\(port)")!
        XCTAssertEqual(final.endpoint, base)

        var unauthorized = URLRequest(url: base.appendingPathComponent("v1/models"))
        unauthorized.timeoutInterval = 30
        let (_, unauthorizedResponse) = try await URLSession.shared.data(for: unauthorized)
        XCTAssertEqual((unauthorizedResponse as? HTTPURLResponse)?.statusCode, 401)

        var request = URLRequest(url: base.appendingPathComponent("v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer modelbar_e2e_key", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "messages": [["role": "user", "content": "Say hello in three words."]],
            "max_tokens": 16,
        ])
        request.timeoutInterval = 120
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let choices = json["choices"] as! [[String: Any]]
        XCTAssertFalse(choices.isEmpty)
        XCTAssertNotNil(json["usage"])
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
