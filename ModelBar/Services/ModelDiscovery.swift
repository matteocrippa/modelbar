import Foundation
import OSLog

actor ModelDiscoveryService {
    private let logger = Logger(subsystem: "ai.modelbar", category: "ModelDiscovery")
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    func discoverModels(customCachePath: String?, kind: ServerKind = .mlxLM) async -> [ModelDescriptor] {
        if kind == .strata {
            return await discoverStrataModels(customCachePath: customCachePath)
        }
        let cacheURL = resolveCacheURL(customCachePath: customCachePath)
        guard fileManager.fileExists(atPath: cacheURL.path) else {
            logger.info("HF cache not found at \(cacheURL.path, privacy: .public)")
            return []
        }

        let previous = Self.loadCacheDisk()
        let scanned = await Task.detached(priority: .userInitiated) {
            Self.scanModels(cacheURL: cacheURL, fileManager: .default, previous: previous)
        }.value
        Self.saveCacheDisk(scanned.cache)
        return scanned.models
    }

    /// Every model the app can serve, regardless of which runtime will launch
    /// it. The runtime is resolved from the selected model afterwards.
    func discoverAllModels(customCachePath: String?) async -> [ModelDescriptor] {
        let mlxModels = await discoverModels(customCachePath: customCachePath, kind: .mlxLM)
        let strataModels = await discoverModels(customCachePath: customCachePath, kind: .strata)
        var byIdentifier: [String: ModelDescriptor] = [:]
        for model in mlxModels + strataModels {
            let key = model.identifier.lowercased()
            if let existing = byIdentifier[key] {
                if existing.runtimeKind == nil && model.runtimeKind != nil {
                    byIdentifier[key] = model
                }
            } else {
                byIdentifier[key] = model
            }
        }
        return byIdentifier.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func discoverStrataModels(customCachePath: String?) async -> [ModelDescriptor] {
        var models: [ModelDescriptor] = []
        let hfCacheURL = resolveCacheURL(customCachePath: customCachePath)

        // 1. Scan a Strata cache directory (if provided or default) for model files.
        let cacheURL: URL
        if let customCachePath, !customCachePath.isEmpty {
            cacheURL = URL(fileURLWithPath: (customCachePath as NSString).expandingTildeInPath)
        } else if let env = ProcessInfo.processInfo.environment["STRATA_HOME"], !env.isEmpty {
            cacheURL = URL(fileURLWithPath: env)
        } else {
            cacheURL = fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".strata/models")
        }
        if fileManager.fileExists(atPath: cacheURL.path) {
            let hfPrefix = hfCacheURL.standardizedFileURL.path + "/"
            let found = Self.scanStrataFiles(in: cacheURL, fileManager: fileManager)
                .filter { !$0.identifier.hasPrefix(hfPrefix) }
            models.append(contentsOf: found)
        }

        // 2. Scan HF cache for strata-engine/* repos (reuse MLX-style inspection, accept all).
        if fileManager.fileExists(atPath: hfCacheURL.path) {
            let previous = Self.loadCacheDisk()
            let scanned = await Task.detached(priority: .userInitiated) {
                Self.scanStrataHFModels(cacheURL: hfCacheURL, fileManager: .default, previous: previous)
            }.value
            // Merge so the MLX entries written by the other scan survive.
            Self.saveCacheDisk(previous.merging(scanned.cache) { _, new in new })
            models.append(contentsOf: scanned.models)
        }

        return models.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private struct ScanResult: Sendable {
        var models: [ModelDescriptor]
        var cache: [String: CachedRepository]
    }

    struct CachedRepository: Codable, Sendable {
        var snapshotDate: Date
        var descriptor: ModelDescriptor?
    }

    private static var cacheFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".modelbar/discovery-cache.json")
    }

    private static func loadCacheDisk() -> [String: CachedRepository] {
        guard let data = try? Data(contentsOf: cacheFileURL) else { return [:] }
        return (try? JSONDecoder().decode([String: CachedRepository].self, from: data)) ?? [:]
    }

    private static func saveCacheDisk(_ cache: [String: CachedRepository]) {
        guard let data = try? JSONEncoder().encode(cache) else { return }
        let url = cacheFileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private func resolveCacheURL(customCachePath: String?) -> URL {
        if let customCachePath, !customCachePath.isEmpty {
            return URL(fileURLWithPath: (customCachePath as NSString).expandingTildeInPath)
        }
        if let hfHome = ProcessInfo.processInfo.environment["HF_HOME"], !hfHome.isEmpty {
            return URL(fileURLWithPath: hfHome).appendingPathComponent("hub")
        }
        return fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/huggingface/hub")
    }

    private static func scanModels(
        cacheURL: URL,
        fileManager: FileManager,
        previous: [String: CachedRepository]
    ) -> ScanResult {
        guard let entries = try? fileManager.contentsOfDirectory(at: cacheURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return ScanResult(models: [], cache: [:])
        }

        var models: [ModelDescriptor] = []
        var cache: [String: CachedRepository] = [:]
        for entry in entries where entry.lastPathComponent.hasPrefix("models--") {
            let key = "mlx3|\(entry.standardizedFileURL.path)"
            let snapshotDate = latestSnapshotDate(in: entry, fileManager: fileManager) ?? .distantPast
            let descriptor: ModelDescriptor?
            if let cached = previous[key], cached.snapshotDate == snapshotDate {
                descriptor = cached.descriptor
            } else {
                descriptor = inspectModelRepository(entry, fileManager: fileManager)
            }
            cache[key] = CachedRepository(snapshotDate: snapshotDate, descriptor: descriptor)
            if let descriptor {
                models.append(descriptor)
            }
        }

        return ScanResult(
            models: models.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending },
            cache: cache
        )
    }

    private static func scanStrataFiles(in directory: URL, fileManager: FileManager) -> [ModelDescriptor] {
        guard let enumerator = fileManager.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        var models: [ModelDescriptor] = []
        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            guard ext == "gguf" || ext == "strata" else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            models.append(ModelDescriptor(
                name: name,
                identifier: url.path,
                localPath: url,
                source: .discovered,
                quantization: nil,
                sizeBytes: size,
                runtimeKind: .strata
            ))
        }
        return models
    }

    private static func scanStrataHFModels(cacheURL: URL, fileManager: FileManager, previous: [String: CachedRepository]) -> ScanResult {
        guard let entries = try? fileManager.contentsOfDirectory(at: cacheURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return ScanResult(models: [], cache: [:])
        }
        var models: [ModelDescriptor] = []
        var cache: [String: CachedRepository] = [:]
        for entry in entries where entry.lastPathComponent.hasPrefix("models--") {
            let identifier = entry.lastPathComponent
                .replacingOccurrences(of: "models--", with: "")
                .replacingOccurrences(of: "--", with: "/")
            guard identifier.lowercased().contains("strata") else { continue }
            let key = "strata|\(entry.standardizedFileURL.path)"
            let snapshotDate = latestSnapshotDate(in: entry, fileManager: fileManager) ?? .distantPast
            let descriptor: ModelDescriptor?
            if let cached = previous[key], cached.snapshotDate == snapshotDate {
                descriptor = cached.descriptor
            } else {
                descriptor = inspectStrataRepository(entry, fileManager: fileManager, identifier: identifier)
            }
            cache[key] = CachedRepository(snapshotDate: snapshotDate, descriptor: descriptor)
            if let descriptor {
                models.append(descriptor)
            }
        }
        return ScanResult(models: models.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }, cache: cache)
    }

    private static func inspectStrataRepository(_ repoURL: URL, fileManager: FileManager, identifier: String) -> ModelDescriptor? {
        guard let snapshot = resolveSnapshot(in: repoURL, fileManager: fileManager) else { return nil }
        let displayName = identifier.split(separator: "/").last.map(String.init) ?? identifier
        return ModelDescriptor(
            name: displayName,
            identifier: identifier,
            localPath: snapshot,
            source: .discovered,
            quantization: nil,
            sizeBytes: totalWeightBytes(in: snapshot, fileManager: fileManager),
            runtimeKind: .strata
        )
    }

    private static func latestSnapshotDate(in repoURL: URL, fileManager: FileManager) -> Date? {
        let snapshotsURL = repoURL.appendingPathComponent("snapshots")
        guard let snapshots = try? fileManager.contentsOfDirectory(
            at: snapshotsURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        return snapshots
            .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
            .max()
    }

    private static func inspectModelRepository(_ repoURL: URL, fileManager: FileManager) -> ModelDescriptor? {
        let repoName = repoURL.lastPathComponent
        let identifier = repoName
            .replacingOccurrences(of: "models--", with: "")
            .replacingOccurrences(of: "--", with: "/")

        guard let snapshot = resolveSnapshot(in: repoURL, fileManager: fileManager) else { return nil }
        let configURL = snapshot.appendingPathComponent("config.json")
        let displayName = identifier.split(separator: "/").last.map(String.init) ?? identifier

        if isLookAtMyQuantModel(snapshotDir: snapshot, identifier: identifier, fileManager: fileManager) {
            guard hasModelWeightFiles(in: snapshot, fileManager: fileManager) else { return nil }
            let metadata: ModelMetadata
            if fileManager.fileExists(atPath: configURL.path) {
                metadata = readModelMetadata(configURL: configURL, identifier: identifier, fileManager: fileManager)
            } else {
                metadata = ModelMetadata(
                    displayName: displayName,
                    quantization: inferQuantization(from: identifier),
                    isMLXCompatible: true,
                    modality: .text
                )
            }
            return ModelDescriptor(
                name: metadata.displayName,
                identifier: identifier,
                localPath: snapshot,
                source: .discovered,
                quantization: metadata.quantization,
                sizeBytes: totalWeightBytes(in: snapshot, fileManager: fileManager),
                modality: metadata.modality,
                runtimeKind: .lookAtMyQuant
            )
        }

        guard fileManager.fileExists(atPath: configURL.path) else { return nil }
        let metadata = readModelMetadata(configURL: configURL, identifier: identifier, fileManager: fileManager)
        guard metadata.isMLXCompatible else { return nil }

        return ModelDescriptor(
            name: metadata.displayName,
            identifier: identifier,
            localPath: snapshot,
            source: .discovered,
            quantization: metadata.quantization,
            sizeBytes: totalWeightBytes(in: snapshot, fileManager: fileManager),
            modality: metadata.modality
        )
    }

    /// Packed LookAtMyQuant checkpoints carry an artifact/manifest marker
    /// instead of an MLX quantization config. The publisher's repos also name
    /// the format in the identifier.
    private static func isLookAtMyQuantModel(snapshotDir: URL, identifier: String, fileManager: FileManager) -> Bool {
        if identifier.lowercased().contains("lookatmyquant") { return true }
        for marker in ["artifact.json", "lamq.json", "split.json"] {
            if fileManager.fileExists(atPath: snapshotDir.appendingPathComponent(marker).path) {
                return true
            }
        }
        let manifestURL = snapshotDir.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let format = (json["format"] as? String)?.lowercased() else { return false }
        let knownFormats = ["inkling", "turbo4", "qwen4", "mistral5", "deepseek", "lamq"]
        return knownFormats.contains { format.hasPrefix($0) }
    }

    private static func totalWeightBytes(in directory: URL, fileManager: FileManager) -> Int64? {
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        var total: Int64 = 0
        var found = false
        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            guard ext == "safetensors" || ext == "npz" || ext == "bin" || ext == "mlx" else { continue }
            let resolved = url.resolvingSymlinksInPath()
            let values = try? resolved.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile ?? true else { continue }
            total += Int64(values?.fileSize ?? 0)
            found = true
        }
        return found ? total : nil
    }

    private static func resolveSnapshot(in repoURL: URL, fileManager: FileManager) -> URL? {
        let snapshotsURL = repoURL.appendingPathComponent("snapshots")
        guard let snapshots = try? fileManager.contentsOfDirectory(at: snapshotsURL, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey], options: [.skipsHiddenFiles]),
              !snapshots.isEmpty else { return nil }

        let refsMain = repoURL.appendingPathComponent("refs/main")
        if let ref = try? String(contentsOf: refsMain, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !ref.isEmpty {
            let refSnapshot = snapshotsURL.appendingPathComponent(ref)
            if fileManager.fileExists(atPath: refSnapshot.path) {
                return refSnapshot
            }
        }

        return snapshots.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }.first
    }

    private struct ModelMetadata {
        var displayName: String
        var quantization: String?
        var isMLXCompatible: Bool
        var modality: ModelModality?
    }

    private static func readModelMetadata(configURL: URL, identifier: String, fileManager: FileManager) -> ModelMetadata {
        let displayName = identifier.split(separator: "/").last.map(String.init) ?? identifier
        guard let data = try? Data(contentsOf: configURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let mlxByName = identifier.localizedCaseInsensitiveContains("mlx")
            return ModelMetadata(displayName: displayName, quantization: inferQuantization(from: identifier), isMLXCompatible: mlxByName, modality: nil)
        }

        let modelType = (json["model_type"] as? String) ?? ""
        let quant = json["quantization"] as? [String: Any]
        let quantBits = quant?["bits"] as? Int
        let quantGroup = quant?["group_size"] as? Int
        let quantization: String? = {
            if let quantBits {
                if let quantGroup { return "\(quantBits)-bit g\(quantGroup)" }
                return "\(quantBits)-bit"
            }
            return inferQuantization(from: identifier)
        }()

        let mlxByName = identifier.localizedCaseInsensitiveContains("mlx")
        let mlxByConfig = json["quantization_config"] != nil || quant != nil || modelType.lowercased().contains("mlx")
        let snapshotDir = configURL.deletingLastPathComponent()
        let hasModelFiles = hasModelWeightFiles(in: snapshotDir, fileManager: fileManager)
        let modality = detectModality(json: json, snapshotDir: snapshotDir, fileManager: fileManager)

        return ModelMetadata(
            displayName: displayName,
            quantization: quantization,
            isMLXCompatible: (mlxByName || mlxByConfig) && hasModelFiles,
            modality: modality
        )
    }

    /// Whether a downloaded MLX repo is a vision/multimodal model that must be
    /// served by `mlx_vlm.server` rather than `mlx_lm.server`.
    ///
    /// The strongest model-agnostic signals are an explicit `vision_config`
    /// and an image/video preprocessor (`preprocessor_config.json` /
    /// `processor_config.json`). A few known VLM `model_type` markers cover
    /// repos that omit a preprocessor file. With no positive signal the model
    /// is treated as text.
    private static func detectModality(json: [String: Any], snapshotDir: URL, fileManager: FileManager) -> ModelModality {
        if json["vision_config"] != nil { return .vision }

        let modelType = ((json["model_type"] as? String) ?? "").lowercased()
        let visionMarkers = [
            "_vl", "-vl", "vlm", "llava", "paligemma", "idefics", "internvl",
            "mllama", "minicpmv", "minicpm_v", "phi3_v", "phi4_multimodal",
            "glm4v", "cogvlm", "deepseek_vl", "deepseek-vl", "janus", "florence",
            "qwen_vl", "qwen2_vl", "qwen2_5_vl", "qwen3_vl",
        ]
        if visionMarkers.contains(where: { modelType.contains($0) }) { return .vision }

        let processorFiles = ["preprocessor_config.json", "processor_config.json", "video_preprocessor_config.json"]
        if processorFiles.contains(where: { fileManager.fileExists(atPath: snapshotDir.appendingPathComponent($0).path) }) {
            return .vision
        }
        return .text
    }

    private static func hasModelWeightFiles(in directory: URL, fileManager: FileManager) -> Bool {
        guard let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return false }
        return files.contains { url in
            let ext = url.pathExtension.lowercased()
            return ext == "safetensors" || ext == "npz" || ext == "bin" || ext == "mlx"
        }
    }

    private static func inferQuantization(from identifier: String) -> String? {
        let lower = identifier.lowercased()
        for bit in ["2bit", "3bit", "4bit", "5bit", "6bit", "8bit"] {
            if lower.contains(bit) || lower.contains(bit.replacingOccurrences(of: "bit", with: "-bit")) {
                return bit.replacingOccurrences(of: "bit", with: "-bit")
            }
        }
        return nil
    }
}
