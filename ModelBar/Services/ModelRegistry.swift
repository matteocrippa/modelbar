import Foundation
import OSLog

actor ModelRegistryService {
    private let logger = Logger(subsystem: "ai.modelbar", category: "ModelRegistry")
    private var manualModels: [ModelDescriptor] = []
    private var discoveredModels: [ModelDescriptor] = []

    func updateDiscovered(_ models: [ModelDescriptor]) {
        discoveredModels = models
    }

    func setManualModels(_ models: [ModelDescriptor]) {
        manualModels = models.filter { $0.source == .manual }
    }

    func allModels() -> [ModelDescriptor] {
        // Manual entries override discovered by identifier to avoid duplicates.
        var byIdentifier: [String: ModelDescriptor] = [:]
        for model in discoveredModels {
            byIdentifier[model.identifier.lowercased()] = model
        }
        for model in manualModels {
            byIdentifier[model.identifier.lowercased()] = model
        }
        return byIdentifier.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func addManualModel(name: String, identifier: String, localPath: URL?) -> ModelDescriptor {
        let descriptor = ModelDescriptor(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            identifier: identifier.trimmingCharacters(in: .whitespacesAndNewlines),
            localPath: localPath,
            source: .manual
        )
        manualModels.removeAll { $0.identifier.lowercased() == descriptor.identifier.lowercased() }
        manualModels.append(descriptor)
        logger.info("Added manual model \(descriptor.identifier, privacy: .public)")
        return descriptor
    }

    func removeModel(id: UUID) {
        manualModels.removeAll { $0.id == id }
        discoveredModels.removeAll { $0.id == id }
    }
}
