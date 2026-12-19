import Foundation

enum ServerState: Equatable, Sendable {
    case stopped
    case starting
    case running
    case stopping
    case error(String)

    var displayName: String {
        switch self {
        case .stopped: "Stopped"
        case .starting: "Starting"
        case .running: "Running"
        case .stopping: "Stopping"
        case .error: "Error"
        }
    }

    var isActive: Bool {
        switch self {
        case .starting, .running, .stopping:
            true
        case .stopped, .error:
            false
        }
    }

    var statusColorName: String {
        switch self {
        case .running: "green"
        case .starting, .stopping: "orange"
        case .error: "red"
        case .stopped: "secondary"
        }
    }

}
