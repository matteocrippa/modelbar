import Foundation
import OSLog

actor ProcessSupervisor {
    private let logger = Logger(subsystem: "ai.modelbar", category: "ProcessSupervisor")

    private var process: Process?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var eventContinuation: AsyncStream<ProcessEvent>.Continuation?

    func start(
        executableURL: URL,
        arguments: [String],
        environment: [String: String],
        currentDirectory: URL? = nil,
        standardInput: Pipe? = nil
    ) throws -> AsyncStream<ProcessEvent> {
        guard process == nil else {
            throw SupervisorError.alreadyRunning
        }

        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = arguments
        proc.environment = environment
        proc.currentDirectoryURL = currentDirectory
        proc.standardInput = standardInput

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let (stream, continuation) = AsyncStream<ProcessEvent>.makeStream()
        eventContinuation = continuation

        proc.terminationHandler = { [weak self] terminatedProcess in
            let status = terminatedProcess.terminationStatus
            let reason = terminatedProcess.terminationReason
            Task { await self?.handleTermination(status: status, reason: reason) }
        }

        do {
            try proc.run()
        } catch {
            continuation.finish()
            eventContinuation = nil
            throw error
        }

        process = proc
        stdoutPipe = outPipe
        stderrPipe = errPipe

        continuation.yield(.started(pid: proc.processIdentifier))
        observe(pipe: outPipe, isStderr: false)
        observe(pipe: errPipe, isStderr: true)

        logger.info("Started process pid=\(proc.processIdentifier, privacy: .public)")
        return stream
    }

    func stop(graceTimeout: Duration = .seconds(5)) async {
        guard let process else { return }
        let pid = process.processIdentifier
        logger.info("Stopping process pid=\(pid, privacy: .public)")

        if process.isRunning {
            process.terminate() // SIGTERM
            let exited = await waitForExit(timeout: graceTimeout)
            if !exited, process.isRunning {
                logger.warning("Process pid=\(pid, privacy: .public) did not exit gracefully, sending SIGKILL")
                kill(pid, SIGKILL)
                _ = await waitForExit(timeout: .seconds(2))
            }
        }

        cleanup()
    }

    func isRunning() -> Bool {
        process?.isRunning ?? false
    }

    func currentPID() -> Int32? {
        process?.processIdentifier
    }

    private func observe(pipe: Pipe, isStderr: Bool) {
        let handle = pipe.fileHandleForReading
        handle.readabilityHandler = { [weak self] fileHandle in
            let data = fileHandle.availableData
            guard !data.isEmpty else { return }
            guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { return }
            Task { await self?.emitOutput(text, isStderr: isStderr) }
        }
    }

    private func emitOutput(_ text: String, isStderr: Bool) {
        let event: ProcessEvent = isStderr ? .stderr(text) : .stdout(text)
        eventContinuation?.yield(event)
    }

    private func handleTermination(status: Int32, reason: Process.TerminationReason) {
        logger.info("Process terminated status=\(status, privacy: .public)")
        eventContinuation?.yield(.terminated(status: status, reason: reason))
        cleanup()
    }

    private func cleanup() {
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        stdoutPipe = nil
        stderrPipe = nil
        eventContinuation?.finish()
        eventContinuation = nil
        process = nil
    }

    private func waitForExit(timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if !(process?.isRunning ?? false) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return !(process?.isRunning ?? false)
    }

    enum SupervisorError: LocalizedError {
        case alreadyRunning

        var errorDescription: String? {
            switch self {
            case .alreadyRunning:
                "A managed process is already running"
            }
        }
    }
}
