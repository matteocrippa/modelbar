import Foundation

enum ModelModality: String, Codable, Sendable {
    case text
    case vision
}

struct ModelDescriptor: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var identifier: String
    var localPath: URL?
    var source: ModelSource
    var quantization: String?
    var sizeBytes: Int64?
    var modality: ModelModality?
    var runtimeKind: ServerKind?

    init(
        id: UUID = UUID(),
        name: String,
        identifier: String,
        localPath: URL? = nil,
        source: ModelSource,
        quantization: String? = nil,
        sizeBytes: Int64? = nil,
        modality: ModelModality? = nil,
        runtimeKind: ServerKind? = nil
    ) {
        self.id = id
        self.name = name
        self.identifier = identifier
        self.localPath = localPath
        self.source = source
        self.quantization = quantization
        self.sizeBytes = sizeBytes
        self.modality = modality
        self.runtimeKind = runtimeKind
    }

    var isVisionModel: Bool { modality == .vision }

    /// Runtime that will serve this model, for display and resolution.
    var resolvedRuntimeName: String? {
        (ServerKind.resolvedRuntime(for: self) ?? runtimeKind)?.displayName
    }

    var displaySubtitle: String {
        var parts: [String] = []
        if let runtimeName = resolvedRuntimeName, !runtimeName.isEmpty {
            parts.append(runtimeName)
        }
        if let quantization, !quantization.isEmpty {
            parts.append(quantization)
        }
        if let sizeBytes, sizeBytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .memory))
        }
        switch source {
        case .discovered:
            parts.append("Local Hugging Face model")
        case .manual:
            parts.append(localPath == nil ? "Hugging Face model ID" : "Local model path")
        }
        return parts.joined(separator: " · ")
    }
}
