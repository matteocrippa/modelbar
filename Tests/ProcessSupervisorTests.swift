import XCTest
@testable import ModelBar

final class ProcessSupervisorTests: XCTestCase {
    func testStartAndStopFakeExecutable() async throws {
        let supervisor = ProcessSupervisor()
        let script = """
        #!/bin/sh
        echo ready
        sleep 10
        """
        let url = try writeTempScript(script)
        let stream = try await supervisor.start(executableURL: url, arguments: [], environment: ProcessInfo.processInfo.environment)

        let started = expectation(description: "started")
        let task = Task {
            for await event in stream {
                if case .started = event {
                    started.fulfill()
                    break
                }
            }
        }

        await fulfillment(of: [started], timeout: 2.0)
        let running = await supervisor.isRunning()
        XCTAssertTrue(running)
        await supervisor.stop()
        task.cancel()

        let stoppedEventually = await waitUntilStopped(supervisor)
        XCTAssertTrue(stoppedEventually)
    }

    func testUnexpectedTerminationEmitsEvent() async throws {
        let supervisor = ProcessSupervisor()
        let script = """
        #!/bin/sh
        echo bye
        exit 7
        """
        let url = try writeTempScript(script)
        let stream = try await supervisor.start(executableURL: url, arguments: [], environment: ProcessInfo.processInfo.environment)

        var sawTerminated = false
        for await event in stream {
            if case .terminated(let status, _) = event {
                XCTAssertEqual(status, 7)
                sawTerminated = true
                break
            }
        }
        XCTAssertTrue(sawTerminated)
    }

    private func writeTempScript(_ contents: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("fake.sh")
        try contents.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func waitUntilStopped(_ supervisor: ProcessSupervisor) async -> Bool {
        for _ in 0..<30 {
            let running = await supervisor.isRunning()
            if !running { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
}
