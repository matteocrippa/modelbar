import Darwin
import XCTest
@testable import ModelBar

private final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func withValue<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class PortConflictResolverTests: XCTestCase {
    func testNoConflictDoesNothing() async throws {
        let resolver = PortConflictResolver(
            runCommand: { _, _ in "" },
            sendSignal: { _, _ in
                XCTFail("Should not signal when port is free")
                return 0
            },
            sleep: { _ in },
            ownPID: 100,
            supervisedPID: { nil }
        )

        try await resolver.resolve(port: 8080) { _ in }
    }

    func testKillsStaleMLXServer() async throws {
        let listeningCalls = Locked(0)
        let signals = Locked<[(pid: Int32, signal: Int32)]>([])
        let logs = Locked<[String]>([])

        let resolver = PortConflictResolver(
            runCommand: { path, _ in
                if path == "/usr/sbin/lsof" {
                    let call = listeningCalls.withValue { count in
                        count += 1
                        return count
                    }
                    return call == 1 ? "4242\n" : ""
                }
                if path == "/bin/ps" {
                    return "/Users/me/.local/bin/mlx_lm.server --model foo --port 8080\n"
                }
                return nil
            },
            sendSignal: { pid, signal in
                signals.withValue { $0.append((pid: pid, signal: signal)) }
                return 0
            },
            sleep: { _ in },
            ownPID: 100,
            supervisedPID: { nil }
        )

        try await resolver.resolve(port: 8080) { line in
            logs.withValue { $0.append(line) }
        }

        let recordedSignals = signals.get()
        XCTAssertEqual(recordedSignals.count, 1)
        XCTAssertEqual(recordedSignals.first?.pid, 4242)
        XCTAssertEqual(recordedSignals.first?.signal, SIGTERM)
        XCTAssertTrue(logs.get().contains(where: { $0.contains("stale MLX server pid 4242") }))
        XCTAssertTrue(logs.get().contains(where: { $0.contains("Port 8080 released") }))
    }

    func testThrowsForForeignProcess() async {
        let resolver = PortConflictResolver(
            runCommand: { path, _ in
                if path == "/usr/sbin/lsof" { return "999\n" }
                if path == "/bin/ps" { return "nginx: master process\n" }
                return nil
            },
            sendSignal: { _, _ in 0 },
            sleep: { _ in },
            ownPID: 100,
            supervisedPID: { nil }
        )

        do {
            try await resolver.resolve(port: 8080) { _ in }
            XCTFail("Expected port conflict error")
        } catch let error as PortConflictResolver.PortConflictError {
            XCTAssertEqual(
                error.errorDescription,
                "Port 8080 is already in use by pid 999 (nginx: master process). Stop that process or choose another port."
            )
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testEscalatesToSIGKILLWhenPortStaysBusy() async {
        let signals = Locked<[(pid: Int32, signal: Int32)]>([])

        let resolver = PortConflictResolver(
            runCommand: { path, _ in
                if path == "/usr/sbin/lsof" { return "4242\n" }
                if path == "/bin/ps" { return "mlx_vlm.server --port 8080\n" }
                return nil
            },
            sendSignal: { pid, signal in
                signals.withValue { $0.append((pid: pid, signal: signal)) }
                return 0
            },
            sleep: { _ in },
            ownPID: 100,
            supervisedPID: { nil }
        )

        do {
            try await resolver.resolve(port: 8080, timeout: .milliseconds(50), killAfter: .milliseconds(10)) { _ in }
            XCTFail("Expected still-in-use error")
        } catch let error as PortConflictResolver.PortConflictError {
            guard case .stillInUse(let port, _) = error else {
                XCTFail("Expected stillInUse, got \(error)")
                return
            }
            XCTAssertEqual(port, 8080)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let recordedSignals = signals.get()
        XCTAssertTrue(recordedSignals.contains(where: { $0.pid == 4242 && $0.signal == SIGTERM }))
        XCTAssertTrue(recordedSignals.contains(where: { $0.pid == 4242 && $0.signal == SIGKILL }))
    }

    func testDoesNotKillOwnOrSupervisedPID() async {
        let resolver = PortConflictResolver(
            runCommand: { path, _ in
                if path == "/usr/sbin/lsof" { return "4242\n" }
                if path == "/bin/ps" { return "mlx_lm.server --port 8080\n" }
                return nil
            },
            sendSignal: { _, _ in
                XCTFail("Should not signal own/supervised PID")
                return 0
            },
            sleep: { _ in },
            ownPID: 100,
            supervisedPID: { 4242 }
        )

        do {
            try await resolver.resolve(port: 8080) { _ in }
            XCTFail("Expected conflict error")
        } catch let error as PortConflictResolver.PortConflictError {
            guard case .occupiedByAnotherProcess(let port, let details) = error else {
                XCTFail("Expected occupiedByAnotherProcess, got \(error)")
                return
            }
            XCTAssertEqual(port, 8080)
            XCTAssertTrue(details.contains("pid 4242"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testRecognizesLookAtMyQuantServerCommand() {
        XCTAssertTrue(PortConflictResolver.isLookAtMyQuantServerCommand(
            "/Users/x/.local/bin/lamq serve shinmegamiboson/Qwen4-35B-A3B-LookAtMyQuant-14.0GB --host 127.0.0.1 --port 8083"
        ))
        XCTAssertTrue(PortConflictResolver.isLookAtMyQuantServerCommand(
            "/Users/x/.local/share/uv/tools/lookatmyquant/bin/python -c <shim> runtime_mlx.cli serve /models/qwen4 --port 8083"
        ))
        XCTAssertFalse(PortConflictResolver.isLookAtMyQuantServerCommand("mlx_lm.server --port 8080"))
        XCTAssertTrue(PortConflictResolver.isManagedMLXServerCommand("mlx_lm.server --port 8080"))
    }

    func testRecognizesStrataServerCommand() {
        XCTAssertTrue(PortConflictResolver.isStrataServerCommand(
            "/Users/x/.local/share/strata/terminal/0.1.77/python/bin/python3 -m serve.server --engine strata --config /Users/x/.local/state/strata/launch/balanced-32k.json --host 127.0.0.1 --port 8097"
        ))
        XCTAssertFalse(PortConflictResolver.isStrataServerCommand("mlx_lm.server --port 8080"))
        XCTAssertFalse(PortConflictResolver.isStrataServerCommand("serve.server --engine mock"))
        XCTAssertFalse(PortConflictResolver.isStrataServerCommand(""))
    }
}