import Foundation
import OSLog

enum ModelDownloadError: LocalizedError {
    case interpreterNotFound
    case processExitedWithStatus(Int32)
    case modelNotFound(String)

    var errorDescription: String? {
        switch self {
        case .interpreterNotFound:
            return "Python interpreter not found for model downloads"
        case .processExitedWithStatus(let status):
            return "Model operation failed with exit status \(status)"
        case .modelNotFound(let identifier):
            return "Model '\(identifier)' not found in cache"
        }
    }
}

struct ModelDownloadProgress: Sendable {
    let fractionCompleted: Double?
    let message: String
}

actor ModelDownloadService {
    private let supervisor = ProcessSupervisor()
    private let runtimeService: PythonEnvironmentService
    private let fileManager = FileManager.default

    init(runtimeService: PythonEnvironmentService = PythonEnvironmentService()) {
        self.runtimeService = runtimeService
    }

    func downloadModel(
        identifier: String,
        variantFiles: [String] = [],
        runtime: RuntimeInfo,
        onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws -> String {
        let interpreter = runtime.pythonPath
            ?? runtime.environmentPath?
                .appendingPathComponent("bin/python")
            ?? runtime.environmentPath?
                .appendingPathComponent("bin/python3")
        guard let interpreter, fileManager.isExecutableFile(atPath: interpreter.path) else {
            // Strata has no Python environment, so fall back to fetching the
            // repository files straight from the Hugging Face Hub.
            return try await downloadThroughHubAPI(identifier: identifier, variantFiles: variantFiles, onProgress: onProgress)
        }
        let script = """
        import sys, json
        from huggingface_hub import snapshot_download
        from tqdm.auto import tqdm as base_tqdm

        class ProgressTqdm(base_tqdm):
            def display(self, msg=None, pos=None):
                try:
                    total = self.total
                    n = self.n
                    frac = (n / total) if total else None
                    desc = self.desc or "Downloading"
                    payload = {"fraction": frac, "n": n, "total": total, "desc": desc}
                    print("MODELBAR_PROGRESS:" + json.dumps(payload), flush=True)
                except Exception:
                    pass
                return super().display(msg=msg, pos=pos)

        snapshot_download(repo_id=sys.argv[1], tqdm_class=ProgressTqdm)
        """
        return try await runProcess(
            executable: interpreter,
            arguments: ["-c", script, identifier],
            environment: await runtimeService.processEnvironment(for: runtime.environmentPath),
            onProgress: onProgress
        )
    }

    func removeCachedModel(identifier: String, runtime: RuntimeInfo?, customCachePath: String? = nil) async throws -> String {
        // Try Python-based removal first if runtime is available
        if let runtime = runtime,
            let interpreter = runtime.pythonPath
                ?? runtime.environmentPath?
                    .appendingPathComponent("bin/python")
                ?? runtime.environmentPath?
                    .appendingPathComponent("bin/python3"),
           fileManager.isExecutableFile(atPath: interpreter.path) {
            return try await runProcess(
                executable: interpreter,
                arguments: ["-m", "mlx_lm", "manage", "--delete", "--pattern", identifier],
                environment: await runtimeService.processEnvironment(for: runtime.environmentPath),
                stdinPayload: "y\n"
            )
        }

        // Fallback: directly remove model files from disk
        return try await Task.detached(priority: .userInitiated) {
            let cacheURL: URL
            if let customCachePath, !customCachePath.isEmpty {
                cacheURL = URL(fileURLWithPath: (customCachePath as NSString).expandingTildeInPath)
            } else if let hfHome = ProcessInfo.processInfo.environment["HF_HOME"], !hfHome.isEmpty {
                cacheURL = URL(fileURLWithPath: hfHome).appendingPathComponent("hub")
            } else {
                cacheURL = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent(".cache/huggingface/hub")
            }

            let repoName = "models--" + identifier.replacingOccurrences(of: "/", with: "--")
            let repoURL = cacheURL.appendingPathComponent(repoName)

            guard FileManager.default.fileExists(atPath: repoURL.path) else {
                throw ModelDownloadError.modelNotFound(identifier)
            }

            try FileManager.default.removeItem(at: repoURL)
            return "Removed \(identifier)"
        }.value
    }

    private func runProcess(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        stdinPayload: String? = nil,
        onProgress: (@Sendable (ModelDownloadProgress) -> Void)? = nil
    ) async throws -> String {
        var standardInput: Pipe? = nil
        if let stdinPayload, !stdinPayload.isEmpty {
            let inPipe = Pipe()
            inPipe.fileHandleForWriting.write(Data(stdinPayload.utf8))
            try inPipe.fileHandleForWriting.close()
            standardInput = inPipe
        }

        let stream = try await supervisor.start(
            executableURL: executable,
            arguments: arguments,
            environment: environment,
            standardInput: standardInput
        )

        var output = ""
        var exitStatus: Int32?
        var stdoutBuffer = ""
        for await event in stream {
            switch event {
            case .started:
                break
            case .stdout(let text):
                output += text
                if let onProgress {
                    stdoutBuffer += text
                    while let range = stdoutBuffer.range(of: "\n") {
                        let line = String(stdoutBuffer[..<range.lowerBound])
                        stdoutBuffer = String(stdoutBuffer[range.upperBound...])
                        parseProgressLine(line, onProgress: onProgress)
                    }
                }
            case .stderr(let text):
                output += text
            case .terminated(let status, _):
                exitStatus = status
            }
        }
        if let onProgress, !stdoutBuffer.isEmpty {
            parseProgressLine(stdoutBuffer, onProgress: onProgress)
        }

        if let status = exitStatus, status != 0 {
            throw ModelDownloadError.processExitedWithStatus(status)
        }
        return output
    }

    private func parseProgressLine(_ line: String, onProgress: @Sendable (ModelDownloadProgress) -> Void) {
        let prefix = "MODELBAR_PROGRESS:"
        guard line.hasPrefix(prefix) else { return }
        let jsonStr = String(line.dropFirst(prefix.count))
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let fraction = obj["fraction"] as? Double
        let desc = obj["desc"] as? String ?? "Downloading"
        let n = obj["n"] as? Double
        let total = obj["total"] as? Double
        let message: String
        if let n, let total, total > 0 {
            message = "\(desc) \(Int(n))/\(Int(total))"
        } else {
            message = desc
        }
        onProgress(ModelDownloadProgress(fractionCompleted: fraction, message: message))
    }

    /// Fetches a Hub repository over plain HTTPS and stores it in the
    /// standard Hugging Face cache layout, so the usual discovery scanner
    /// picks it up afterwards. Used when no Python runtime exists.
    private func downloadThroughHubAPI(
        identifier: String,
        variantFiles: [String],
        onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws -> String {
        guard let repoInfoURL = URL(string: "https://huggingface.co/api/models/\(identifier)") else {
            throw ModelDownloadError.modelNotFound(identifier)
        }
        let decoder = JSONDecoder()
        let (infoData, response) = try await URLSession.shared.data(from: repoInfoURL)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let repo = try? decoder.decode(HubRepoInfo.self, from: infoData) else {
            throw ModelDownloadError.modelNotFound(identifier)
        }

        let tree = try await fetchHubTree(identifier: identifier)
        let files = Self.selectHubFiles(tree: tree, siblings: repo.siblings, variantPaths: Set(variantFiles))
        guard !files.isEmpty else {
            throw ModelDownloadError.modelNotFound(identifier)
        }

        let repoDirectory = Self.hubCacheURL()
            .appendingPathComponent("models--\(identifier.replacingOccurrences(of: "/", with: "--"))")
        let snapshotDirectory = repoDirectory
            .appendingPathComponent("snapshots")
            .appendingPathComponent(repo.sha)
        try fileManager.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)

        let totalBytes = max(files.reduce(Int64(0)) { $0 + $1.size }, 1)
        var completedBytes: Int64 = 0

        for file in files {
            let destination = snapshotDirectory.appendingPathComponent(file.path)
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let fileURL = URL(string: "https://huggingface.co/\(identifier)/resolve/\(repo.sha)/\(file.path)") else {
                continue
            }
            let temporaryURL = try await downloadFile(from: fileURL) { [totalBytes, completedBytes, onProgress] written, expected in
                let done = Double(completedBytes + written)
                let total = expected.map { Double(completedBytes + $0) } ?? Double(totalBytes)
                onProgress(ModelDownloadProgress(
                    fractionCompleted: total > 0 ? min(done / total, 1) : nil,
                    message: file.path
                ))
            }
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: temporaryURL, to: destination)

            completedBytes += try Self.fileSize(at: destination) ?? file.size
            onProgress(ModelDownloadProgress(
                fractionCompleted: min(Double(completedBytes) / Double(totalBytes), 1),
                message: file.path
            ))
        }

        let refsDirectory = repoDirectory.appendingPathComponent("refs")
        try fileManager.createDirectory(at: refsDirectory, withIntermediateDirectories: true)
        try repo.sha.write(to: refsDirectory.appendingPathComponent("main"), atomically: true, encoding: .utf8)

        return "Downloaded \(identifier) to \(snapshotDirectory.path)"
    }

    private func downloadFile(
        from url: URL,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> URL {
        let delegate = DownloadProgressDelegate(onProgress: onProgress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (temporaryURL, response) = try await session.download(from: url)
        let http = response as? HTTPURLResponse
        guard let http, (200...299).contains(http.statusCode) else {
            throw ModelDownloadError.processExitedWithStatus(Int32(http?.statusCode ?? -1))
        }
        return temporaryURL
    }

    private func fetchHubTree(identifier: String) async throws -> [HubRepoFile] {
        guard let url = URL(string: "https://huggingface.co/api/models/\(identifier)/tree/main?recursive=true") else {
            return []
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return []
        }
        return (try? JSONDecoder().decode([HubRepoFile].self, from: data))?
            .filter { $0.type == "file" } ?? []
    }

    /// Picks the chosen variant's weight files plus the small configuration
    /// files a server needs, instead of every variant a repository bundles.
    private static func selectHubFiles(tree: [HubRepoFile], siblings: [HubRepoFile], variantPaths: Set<String>) -> [HubRepoFile] {
        let known = tree.isEmpty ? siblings : tree
        let usable = known.filter { !isIgnoredHubFile($0.path) }
        if isPackedHubRepo(known) {
            return usable
        }
        let others = usable.filter { !isWeightFile($0.path) && isRuntimeConfigFile($0.path) }

        if !variantPaths.isEmpty {
            return usable.filter { variantPaths.contains($0.path) } + others
        }

        let weights = usable.filter { isWeightFile($0.path) }
        guard !weights.isEmpty else { return others }

        let candidates = weights.map { HFModelResult.WeightFile(path: $0.path, size: $0.size) }
        let selectedPaths = Set(HFModelResult.makeVariants(from: candidates).first?.files.map(\.path) ?? [])
        return weights.filter { selectedPaths.contains($0.path) } + others
    }

    private static func isPackedHubRepo(_ files: [HubRepoFile]) -> Bool {
        files.contains { file in
            let path = file.path.lowercased()
            return path == "artifact.json"
                || path == "manifest.json"
                || path == "lamq.json"
                || path == "split.json"
                || path.contains("_packed.")
        }
    }

    private static func isWeightFile(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ["strata", "gguf", "safetensors", "npz", "bin", "mlx"].contains(ext)
    }

    private static func isRuntimeConfigFile(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ["json", "jinja", "model", "txt", "yaml"].contains(ext)
            || (path as NSString).lastPathComponent == "tokenizer.model"
            || path.hasPrefix("tokenizer/")
    }

    private struct HubRepoFile: Decodable {
        let type: String?
        let path: String
        let rfilename: String
        let size: Int64

        private enum CodingKeys: String, CodingKey {
            case type, path, rfilename, size
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try container.decodeIfPresent(String.self, forKey: .type)
            let path = try container.decodeIfPresent(String.self, forKey: .path)
            let rfilename = try container.decodeIfPresent(String.self, forKey: .rfilename)
            self.path = path ?? rfilename ?? ""
            self.rfilename = self.path
            size = (try container.decodeIfPresent(Int64.self, forKey: .size)) ?? 0
        }
    }

    private struct HubRepoInfo: Decodable {
        let sha: String
        let siblings: [HubRepoFile]
    }

    private static func hubCacheURL() -> URL {
        if let hfHome = ProcessInfo.processInfo.environment["HF_HOME"], !hfHome.isEmpty {
            return URL(fileURLWithPath: hfHome).appendingPathComponent("hub")
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/huggingface/hub")
    }

    private static func isIgnoredHubFile(_ name: String) -> Bool {
        name.hasPrefix(".git")
            || name.hasPrefix("assets/")
            || name.hasSuffix(".md")
            || name.hasSuffix(".svg")
            || name.hasSuffix(".png")
            || name.hasSuffix(".jpg")
            || name.hasPrefix("SHA256SUMS")
    }

    private static func fileSize(at url: URL) throws -> Int64? {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.int64Value
    }
}
