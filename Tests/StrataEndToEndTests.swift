import XCTest
@testable import ModelBar

/// End-to-end check of the real Start flow against the Strata install and a
/// locally downloaded model. The model has to fit in GPU memory: on a 32 GB
/// Mac the 128k-context launch leaves 0 MiB free and the engine stops while
/// loading, so this test asks for a 32k context. Loading takes a while (tens of
/// seconds to minutes), so it polls until the server answers.
///
/// Env:
/// - MODELBAR_E2E=1 enables it (opt-in: it loads a real model and can take minutes).
/// - MODELBAR_E2E_MODEL overrides the model folder (defaults to the Qwen4 snapshot).
final class StrataEndToEndTests: XCTestCase {
    private static let defaultModelPath = NSHomeDirectory()
        + "/.cache/huggingface/hub/models--strata-engine--Qwen4-35B-A3B-Strata/snapshots/7075570aadec5c33168c9295521d032bc2b83c48"

    func testStartFlowBringsUpRealServerAndAnswersChat() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MODELBAR_E2E"] == "1")

        let modelPath = ProcessInfo.processInfo.environment["MODELBAR_E2E_MODEL"] ?? Self.defaultModelPath
        let modelFolder = URL(fileURLWithPath: modelPath)
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: modelFolder.path),
            "E2E model not downloaded at \(modelFolder.path)"
        )

        let port = Self.freePort()
        var configuration = ServerConfiguration.default
        configuration.serverKind = .strata
        configuration.port = port
        configuration.updateProfile(for: .strata) {
            $0.additionalArguments = ["--context", "32k"]
        }
        let model = ModelDescriptor(
            name: "E2E",
            identifier: modelFolder.lastPathComponent,
            localPath: modelFolder,
            source: .discovered
        )

        let coordinator = ServerCoordinator()
        addTeardownBlock { @Sendable in
            _ = await coordinator.stop(reason: "E2E teardown")
            _ = await Self.runStrata(["launch", "--stop"])
        }

        let started = await coordinator.start(configuration: configuration, model: model)
        if case .error(let message) = started.state {
            XCTFail("Start failed: \(message)\nLog: \(started.logs.suffix(40).joined(separator: "\n"))")
            return
        }

        // The launcher hands off to a detached server and exits; readiness is
        // the server answering /v1/models, which can take minutes.
        var final = started
        for _ in 0..<300 {
            final = await coordinator.snapshot()
            if final.state == .running { break }
            if case .error = final.state { break }
            try await Task.sleep(for: .seconds(2))
        }

        if case .error(let message) = final.state {
            let coordinatorLog = final.logs.suffix(40).joined(separator: "\n")
            let log = await Self.engineLogTail()
            XCTFail("Server reported an error: \(message)\nCoordinator log:\n\(coordinatorLog)\nEngine log:\n\(log)")
            return
        }
        let logTail = await Self.engineLogTail()
        let coordinatorLog = final.logs.suffix(40).joined(separator: "\n")
        XCTAssertEqual(
            final.state,
            .running,
            "Server never became ready.\nCoordinator log:\n\(coordinatorLog)\nEngine log:\n\(logTail)"
        )
        let base = URL(string: "http://127.0.0.1:\(port)")!
        var request = URLRequest(url: base.appendingPathComponent("v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "messages": [["role": "user", "content": "Reply with one word."]],
            "max_tokens": 24,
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

    private static func engineLogTail() async -> String {
        let log = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".local/state/strata/launch")
        guard let files = try? FileManager.default.contentsOfDirectory(at: log, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return "no engine log found"
        }
        let newest = files
            .filter { $0.lastPathComponent.hasSuffix(".engine.log") }
            .max { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da < db
            }
        guard let newest, let text = try? String(contentsOf: newest, encoding: .utf8) else {
            return "no engine log found"
        }
        return text.split(separator: "\n").suffix(25).joined(separator: "\n")
    }

    private static func runStrata(_ arguments: [String]) async -> String {
        let binary = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/bin/strata")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            return "strata binary not found"
        }
        return await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = binary
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.terminationHandler = { _ in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: String(data: data, encoding: .utf8) ?? "")
            }
            try? process.run()
        }
    }
}
