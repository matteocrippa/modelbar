import Foundation
import Metal

enum MemoryMode: String, Codable, CaseIterable, Hashable, Sendable {
    case balanced
    case max

    var displayName: String {
        switch self {
        case .balanced: "Balanced"
        case .max: "Max"
        }
    }

    /// The share of the GPU working set the server may use.
    var budgetFraction: Double {
        switch self {
        case .balanced: 0.75
        case .max: 1.0
        }
    }
}

enum MemoryBudget {
    static var workingSetBytes: Int64 {
        guard let device = MTLCreateSystemDefaultDevice() else { return 0 }
        return Int64(device.recommendedMaxWorkingSetSize)
    }

    static func budgetBytes(for mode: MemoryMode) -> Int64 {
        Int64(Double(workingSetBytes) * mode.budgetFraction)
    }
}
