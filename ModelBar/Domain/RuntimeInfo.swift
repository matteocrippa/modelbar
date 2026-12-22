import Foundation

struct RuntimeInfo: Equatable, Sendable {
    var pythonPath: URL?
    var environmentPath: URL?
    var mlxLMVersion: String?
    var mlxVLMVersion: String? = nil
    var mlxLMExecutablePath: URL?
    var mlxVLMExecutablePath: URL?
    var lookAtMyQuantExecutablePath: URL? = nil
    var strataExecutablePath: URL?
    var version: String?
    var isValid: Bool
    var statusMessage: String
    var checkedPaths: [String]
    var lastResponseTime: Double?
    var responseTimeHistory: [Double]?

    static let missing = RuntimeInfo(
        pythonPath: nil,
        environmentPath: nil,
        mlxLMVersion: nil,
        mlxLMExecutablePath: nil,
        mlxVLMExecutablePath: nil,
        strataExecutablePath: nil,
        version: nil,
        isValid: false,
        statusMessage: "MLX runtime not found. Set a Python environment path containing bin/mlx_lm.server or bin/mlx_vlm.server.",
        checkedPaths: []
    )

    func executable(for kind: ServerKind) -> URL? {
        switch kind {
        case .mlxLM: mlxLMExecutablePath
        case .mlxVLM: mlxVLMExecutablePath
        case .lookAtMyQuant: lookAtMyQuantExecutablePath
        case .strata: strataExecutablePath
        }
    }

    func isValid(for kind: ServerKind) -> Bool {
        executable(for: kind) != nil
    }

    /// Installed version for this specific runtime, when known.
    func installedVersion(for kind: ServerKind) -> String? {
        switch kind {
        case .mlxLM: mlxLMVersion
        case .mlxVLM: mlxVLMVersion
        case .lookAtMyQuant, .strata: version
        }
    }

    func statusMessage(for kind: ServerKind) -> String {
        if isValid(for: kind) {
            if kind == .mlxLM, let mlxLMVersion {
                return "MLX LM ready · mlx-lm \(mlxLMVersion)"
            }
            if kind == .mlxVLM, let mlxVLMVersion {
                return "MLX VLM ready · mlx-vlm \(mlxVLMVersion)"
            }
            if kind.isMLX == false, let version {
                return "\(kind.displayName) ready · \(kind.executableName) \(version)"
            }
            if let mlxLMVersion {
                return "\(kind.displayName) ready · mlx-lm \(mlxLMVersion)"
            }
            if let mlxVLMVersion {
                return "\(kind.displayName) ready · mlx-vlm \(mlxVLMVersion)"
            }
            return "\(kind.displayName) ready"
        }
        switch kind {
        case .mlxLM, .mlxVLM, .lookAtMyQuant:
            return "\(kind.displayName) not found in selected environment"
        case .strata:
            return "strata not found. Install Strata or set a runtime path containing the strata executable."
        }
    }
}
