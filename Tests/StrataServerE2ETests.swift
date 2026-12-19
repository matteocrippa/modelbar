import XCTest
@testable import ModelBar

/// End-to-end HTTP test against a real `strata serve` process running the
/// scripted mock engine: no GPU, no model load, but the real server, the real
/// routes and the real JSON shapes. Skips when the strata binary is absent.
final class StrataServerE2ETests: XCTestCase {
    private var server: Process?
    private var baseURL: URL!
    private var workDirectory: URL!

    override func setUp() async throws {
        let binary = Self.strataBinary()
        try XCTSkipUnless(
            FileManager.default.isExecutableFile(atPath: binary.path),
            "strata is not installed"
        )

        let port = 8099
        baseURL = URL(string: "http://127.0.0.1:\(port)")!
        workDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("modelbar-strata-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        let tokenizer = workDirectory.appendingPathComponent("tokenizer")
        try FileManager.default.createDirectory(at: tokenizer, withIntermediateDirectories: true)
        try #"{"version":"1.0","model":{"type":"BPE","vocab":{"a":0,"b":1,"<unk>":2},"merges":[]},"added_tokens":[]}"#
            .write(to: tokenizer.appendingPathComponent("tokenizer.json"), atomically: true, encoding: .utf8)

        let profile = workDirectory.appendingPathComponent("profile.json")
        let profileJSON = """
        {"model_name":"e2e-mock","arch":"qwen4exp_q4_lite","exe":"mock","args":[],"tokenizer":"\(tokenizer.path)"}
        """
        try profileJSON.write(to: profile, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = binary
        process.arguments = ["serve", "--profile", profile.path, "--engine", "mock", "--port", String(port), "--output", "jsonl"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        server = process

        let checker = HealthChecker()
        do {
            try await checker.waitUntilReady(baseURL: baseURL, timeout: .seconds(30))
        } catch {
            process.terminate()
            XCTFail("strata mock server did not become ready on port \(port)")
            return
        }
        addTeardownBlock { @Sendable [process] in
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
    }

    override func tearDown() async throws {
        if let server, server.isRunning {
            server.terminate()
            server.waitUntilExit()
        }
        if let workDirectory {
            try? FileManager.default.removeItem(at: workDirectory)
        }
    }

    private static func strataBinary() -> URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/bin/strata")
    }

    private func post(_ path: String, body: [String: Any]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, response as! HTTPURLResponse)
    }

    func testModelsEndpointReportsLoadedMockModel() async throws {
        let (data, response) = try await URLSession.shared.data(from: baseURL.appendingPathComponent("v1/models"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let models = json["data"] as! [[String: Any]]
        XCTAssertEqual(models.first?["id"] as? String, "e2e-mock")
    }

    func testHealthEndpointAnswers() async throws {
        let (_, response) = try await URLSession.shared.data(from: baseURL.appendingPathComponent("health"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    func testChatCompletionReturnsOpenAIResponse() async throws {
        let (data, response) = try await post("v1/chat/completions", body: [
            "messages": [["role": "user", "content": "hi"]],
            "max_tokens": 8,
        ])
        XCTAssertEqual(response.statusCode, 200)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(json["object"] as? String, "chat.completion")
        let choices = json["choices"] as! [[String: Any]]
        XCTAssertEqual(choices.first?["index"] as? Int, 0)
        let message = choices.first?["message"] as! [String: Any]
        XCTAssertEqual(message["role"] as? String, "assistant")
        XCTAssertNotNil(json["usage"])
    }

    func testChatCompletionStreamsServerSentEvents() async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "messages": [["role": "user", "content": "hi"]],
            "max_tokens": 8,
            "stream": true,
        ])
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("chat.completion.chunk"))
        XCTAssertTrue(text.contains("[DONE]"))
    }

    func testAnthropicMessagesEndpointAnswers() async throws {
        let (data, response) = try await post("v1/messages", body: [
            "max_tokens": 8,
            "messages": [["role": "user", "content": "hi"]],
        ])
        XCTAssertEqual(response.statusCode, 200)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(json["type"] as? String, "message")
        XCTAssertEqual(json["role"] as? String, "assistant")
        XCTAssertNotNil(json["content"])
    }

    func testInvalidJSONReturnsStructuredError() async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("not json".utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 400)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let error = json["error"] as! [String: Any]
        XCTAssertEqual(error["type"] as? String, "invalid_request_error")
    }
}
