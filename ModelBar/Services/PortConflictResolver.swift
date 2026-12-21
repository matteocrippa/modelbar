import Darwin
import Foundation

struct PortConflictResolver: Sendable {
    struct Listener: Sendable {
        let pid: Int32
        let command: String
    }

    enum PortConflictError: LocalizedError, Equatable {
        case occupiedByAnotherProcess(port: Int, details: String)
        case stillInUse(port: Int, details: String)

        var errorDescription: String? {
            switch self {
            case .occupiedByAnotherProcess(let port, let details):
                "Port \(port) is already in use by \(details). Stop that process or choose another port."
            case .stillInUse(let port, let details):
                "Port \(port) is still in use after terminating stale MLX server (\(details))."
            }
        }
    }

    var runCommand: @Sendable (_ launchPath: String, _ arguments: [String]) async -> String?
    var sendSignal: @Sendable (_ pid: Int32, _ signal: Int32) -> Int32
    var sleep: @Sendable (Duration) async -> Void
    var ownPID: Int32
    var supervisedPID: @Sendable () async -> Int32?

    init(
        runCommand: @escaping @Sendable (_ launchPath: String, _ arguments: [String]) async -> String? = PortConflictResolver.defaultRunCommand,
        sendSignal: @escaping @Sendable (_ pid: Int32, _ signal: Int32) -> Int32 = { Darwin.kill($0, $1) },
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        ownPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        supervisedPID: @escaping @Sendable () async -> Int32? = { nil }
    ) {
        self.runCommand = runCommand
        self.sendSignal = sendSignal
        self.sleep = sleep
        self.ownPID = ownPID
        self.supervisedPID = supervisedPID
    }

    func resolve(
        port: Int,
        timeout: Duration = .seconds(5),
        killAfter: Duration = .seconds(2),
        log: @Sendable (String) -> Void
    ) async throws {
        let pids = await listeningPIDs(on: port)
        guard !pids.isEmpty else { return }

        var foreign: [Listener] = []
        var mlxPIDs: [Listener] = []

        for pid in pids {
            guard let command = await commandLine(for: pid), !command.isEmpty else {
                let stillListening = await listeningPIDs(on: port)
                if stillListening.contains(pid) {
                    foreign.append(Listener(pid: pid, command: "<unknown>"))
                }
                continue
            }
            let listener = Listener(pid: pid, command: command)
            if Self.isManagedMLXServerCommand(command) {
                mlxPIDs.append(listener)
            } else {
                foreign.append(listener)
            }
        }

        guard foreign.isEmpty else {
            let details = foreign.map { "pid \($0.pid) (\($0.command))" }.joined(separator: ", ")
            throw PortConflictError.occupiedByAnotherProcess(port: port, details: details)
        }

        let currentSupervisedPID = await supervisedPID()
        for entry in mlxPIDs {
            if entry.pid == ownPID || entry.pid == currentSupervisedPID {
                throw PortConflictError.occupiedByAnotherProcess(port: port, details: "pid \(entry.pid) (\(entry.command))")
            }
            log("Port \(port) is in use by stale MLX server pid \(entry.pid); terminating it")
            _ = sendSignal(entry.pid, SIGTERM)
        }

        let released = await waitForPortRelease(port: port, timeout: timeout, killAfter: killAfter, log: log)
        guard released else {
            let details = mlxPIDs.map { "pid \($0.pid)" }.joined(separator: ", ")
            throw PortConflictError.stillInUse(port: port, details: details)
        }
        log("Port \(port) released")
    }

    func listeningPIDs(on port: Int) async -> [Int32] {
        guard let output = await runCommand("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-t"]) else {
            return []
        }
        return output
            .split(whereSeparator: \.isNewline)
            .compactMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { $0 > 0 }
    }

    func commandLine(for pid: Int32) async -> String? {
        (await runCommand("/bin/ps", ["-p", String(pid), "-o", "command="]))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isMLXServerCommand(_ command: String) -> Bool {
        let lower = command.lowercased()
        return lower.contains("mlx_lm.server") || lower.contains("mlx_vlm.server")
    }

    /// LookAtMyQuant serves through `lamq serve` or the memory shim wrapping
    /// `runtime_mlx.cli`; both belong to the MLX family and can be reclaimed.
    static func isLookAtMyQuantServerCommand(_ command: String) -> Bool {
        let lower = command.lowercased()
        return lower.contains("runtime_mlx.cli serve")
            || (lower.contains("lamq") && lower.contains(" serve"))
    }

    static func isManagedMLXServerCommand(_ command: String) -> Bool {
        isMLXServerCommand(command) || isLookAtMyQuantServerCommand(command)
    }

    /// Strata's detached server keeps running after the launcher exits, so a
    /// leftover one blocks the port exactly like a stale MLX server would.
    static func isStrataServerCommand(_ command: String) -> Bool {
        let lower = command.lowercased()
        return lower.contains("serve.server") && lower.contains("strata")
    }

    private func waitForPortRelease(port: Int, timeout: Duration, killAfter: Duration, log: @Sendable (String) -> Void) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        let killDeadline = ContinuousClock.now + killAfter
        var sentKill = false

        while ContinuousClock.now < deadline {
            let pids = await listeningPIDs(on: port)
            if pids.isEmpty { return true }

            if !sentKill, ContinuousClock.now >= killDeadline {
                for pid in pids {
                    let command = await commandLine(for: pid) ?? ""
                    guard Self.isManagedMLXServerCommand(command) else { continue }
                    log("Escalating to SIGKILL for pid \(pid)")
                    _ = sendSignal(pid, SIGKILL)
                }
                sentKill = true
            }

            await sleep(.milliseconds(200))
        }

        return await listeningPIDs(on: port).isEmpty
    }

    private static func defaultRunCommand(_ launchPath: String, _ arguments: [String]) async -> String? {
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launchPath)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = Pipe()
            do {
                try process.run()
            } catch {
                return nil
            }
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)
        }.value
    }
}