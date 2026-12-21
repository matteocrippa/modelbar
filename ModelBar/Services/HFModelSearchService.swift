import Foundation
import OSLog

struct HFModelResult: Identifiable, Sendable, Hashable {
    var id: String { repoID }
    let repoID: String
    let downloads: Int
    let likes: Int
    let updatedAt: Date?
    let variants: [Variant]
    let tags: [String]

    struct WeightFile: Sendable, Hashable {
        let path: String
        let size: Int64
    }

    /// One runnable set of weight files: a single file, or all shards of a
    /// sharded model.
    struct Variant: Identifiable, Sendable, Hashable {
        var id: String { displayName }
        let files: [WeightFile]

        var displayName: String {
            files.first.map { ($0.path as NSString).lastPathComponent } ?? "Variant"
        }

        var sizeBytes: Int64 {
            files.reduce(Int64(0)) { $0 + $1.size }
        }
    }

    init(
        repoID: String,
        downloads: Int,
        likes: Int,
        updatedAt: Date?,
        variants: [Variant] = [],
        tags: [String]
    ) {
        self.repoID = repoID
        self.downloads = downloads
        self.likes = likes
        self.updatedAt = updatedAt
        self.variants = variants
        self.tags = tags
    }

    var displayName: String {
        repoID.split(separator: "/").last.map(String.init) ?? repoID
    }

    /// The best-ranked variant, used as the default until the user picks one.
    var defaultVariant: Variant? {
        variants.first
    }

    func sizeText(for variant: Variant?) -> String? {
        guard let bytes = variant?.sizeBytes ?? variants.first?.sizeBytes, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
    }
}

extension HFModelResult {
    /// Groups weight files into runnable variants. Sharded files
    /// (e.g. `model-00001-of-00003.safetensors`) are kept together, while
    /// alternative variants (`*-Compact.strata`, `*-Balanced.strata`) become
    /// separate selectable options, best-ranked first.
    static func makeVariants(from files: [WeightFile], packed: Bool = false) -> [Variant] {
        guard !files.isEmpty else { return [] }
        if packed {
            return [Variant(files: files.sorted { $0.path < $1.path })]
        }
        let shards = files.filter { isShard($0.path) }
        if shards.count == files.count, !shards.isEmpty {
            return [Variant(files: shards.sorted { $0.path < $1.path })]
        }
        return files
            .map { Variant(files: [$0]) }
            .sorted { lhs, rhs in
                let lhsScore = variantScore(lhs.files[0].path), rhsScore = variantScore(rhs.files[0].path)
                return lhsScore == rhsScore ? lhs.sizeBytes < rhs.sizeBytes : lhsScore > rhsScore
            }
    }

    static func variantScore(_ path: String) -> Int {
        let name = path.lowercased()
        var score = 0
        if name.contains("mtp") || name.contains("ptq") { score -= 2 }
        if name.contains("vision") { score -= 2 }
        if name.contains("loop") { score -= 1 }
        if name.contains("balanced") { score += 1 }
        return score
    }

    static func isShard(_ path: String) -> Bool {
        path.lowercased().contains("-of-")
    }

    /// Packed LookAtMyQuant checkpoints spread weights across many small files
    /// (`layer_00_packed.safetensors`, `experts_layer_*.bin`, `weights.bin`)
    /// that all load together, so they must not be split into separate variants.
    static func isPackedRepo(repoID: String, tags: [String], paths: [String]) -> Bool {
        if repoID.lowercased().contains("lookatmyquant") { return true }
        if tags.contains(where: { $0.lowercased() == "lookatmyquant" }) { return true }
        let lowerPaths = paths.map { $0.lowercased() }
        if lowerPaths.contains(where: {
            $0 == "artifact.json"
                || $0 == "manifest.json"
                || $0 == "lamq.json"
                || $0 == "split.json"
                || $0.contains("_packed.")
        }) {
            return true
        }
        return false
    }
}

actor HFModelSearchService {
    private let logger = Logger(subsystem: "ai.modelbar", category: "HFSearch")
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func search(query: String, sources: [HFSearchSource], limit: Int = 30) async throws -> [HFModelResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let optionalSources: [HFSearchSource?] = sources.isEmpty ? [nil] : sources.map { Optional($0) }
        let batches = await withTaskGroup(of: [HFModelResult]?.self) { group in
            for source in optionalSources {
                group.addTask { [self] in
                    try? await fetch(query: trimmed, source: source, limit: limit)
                }
            }
            var collected: [[HFModelResult]] = []
            for await batch in group {
                if let batch { collected.append(batch) }
            }
            return collected
        }
        guard !batches.isEmpty else {
            throw URLError(.badServerResponse)
        }

        var merged: [String: HFModelResult] = [:]
        for batch in batches {
            for result in batch where merged[result.repoID] == nil {
                merged[result.repoID] = result
            }
        }
        let sorted = merged.values.sorted { lhs, rhs in
            if lhs.downloads != rhs.downloads { return lhs.downloads > rhs.downloads }
            if lhs.likes != rhs.likes { return lhs.likes > rhs.likes }
            return lhs.repoID < rhs.repoID
        }
        return await withSizes(for: Array(sorted.prefix(limit)))
    }

    private func fetch(query: String, source: HFSearchSource?, limit: Int) async throws -> [HFModelResult] {
        var components = URLComponents(string: "https://huggingface.co/api/models")!
        var items = [
            URLQueryItem(name: "sort", value: "downloads"),
            URLQueryItem(name: "direction", value: "-1"),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "full", value: "true"),
        ]
        if !query.isEmpty {
            items.append(URLQueryItem(name: "search", value: query))
        }
        if let source {
            switch source {
            case .author(let author):
                if !author.isEmpty {
                    items.append(URLQueryItem(name: "author", value: author))
                }
            case .tag(let tag):
                if !tag.isEmpty {
                    items.append(URLQueryItem(name: "filter", value: tag))
                }
            }
        }
        components.queryItems = items
        guard let url = components.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return json.compactMap(Self.makeResult)
    }

    /// The listing endpoint omits per-file sizes, so each repository's file
    /// tree is fetched in parallel and the real on-disk size is reported.
    private func withSizes(for results: [HFModelResult]) async -> [HFModelResult] {
        await withTaskGroup(of: (Int, HFModelResult).self) { group in
            for (index, result) in results.enumerated() {
                group.addTask { [self] in
                    let files = await treeFiles(for: result.repoID)
                    guard !files.isEmpty else { return (index, result) }
                    let weights = files.filter { Self.isWeightFile($0.path) }
                    let packed = HFModelResult.isPackedRepo(
                        repoID: result.repoID,
                        tags: result.tags,
                        paths: files.map(\.path)
                    )
                    let updated = HFModelResult(
                        repoID: result.repoID,
                        downloads: result.downloads,
                        likes: result.likes,
                        updatedAt: result.updatedAt,
                        variants: HFModelResult.makeVariants(from: weights, packed: packed),
                        tags: result.tags
                    )
                    return (index, updated)
                }
            }
            var byIndex: [Int: HFModelResult] = [:]
            for await (index, result) in group {
                byIndex[index] = result
            }
            return results.indices.compactMap { byIndex[$0] }
        }
    }

    private func treeFiles(for repoID: String) async -> [HFModelResult.WeightFile] {
        guard let url = URL(string: "https://huggingface.co/api/models/\(repoID)/tree/main?recursive=true") else {
            return []
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                return []
            }
            return json.compactMap { entry in
                guard (entry["type"] as? String) == "file",
                      let path = entry["path"] as? String,
                      let size = (entry["size"] as? NSNumber)?.int64Value,
                      size > 0 else { return nil }
                return HFModelResult.WeightFile(path: path, size: size)
            }
        } catch {
            logger.debug("Tree lookup failed for \(repoID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    private static func isWeightFile(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ["strata", "gguf", "safetensors", "npz", "bin", "mlx"].contains(ext)
    }

    private static func makeResult(from entry: [String: Any]) -> HFModelResult? {
        guard let repoID = entry["id"] as? String else { return nil }
        let updated = (entry["lastModified"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        return HFModelResult(
            repoID: repoID,
            downloads: (entry["downloads"] as? NSNumber)?.intValue ?? 0,
            likes: (entry["likes"] as? NSNumber)?.intValue ?? 0,
            updatedAt: updated,
            tags: entry["tags"] as? [String] ?? []
        )
    }
}
