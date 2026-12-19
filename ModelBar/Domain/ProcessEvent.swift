import Foundation

enum ProcessEvent: Sendable {
    case started(pid: Int32)
    case stdout(String)
    case stderr(String)
    case terminated(status: Int32, reason: Process.TerminationReason)
}
