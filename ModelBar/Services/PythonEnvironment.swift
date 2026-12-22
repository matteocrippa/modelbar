import Foundation
import OSLog

actor PythonEnvironmentService {
    private let logger = Logger(subsystem: "ai.modelbar", category: "PythonEnvironment")
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    func discoverRuntime(configuredPath: String?, for kind: ServerKind) async -> RuntimeInfo {
        if kind == .strata {
            return await discoverStrataRuntime(configuredPath: configuredPath)
        }
        if kind == .lookAtMyQuant {
            return await discoverLookAtMyQuantRuntime(configuredPath: configuredPath)
        }
        // When an explicit path is provided, honor it exclusively so a user-chosen
        // environment is not silently replaced by another one found on the system.
        let candidates: [URL]
        if let configuredPath, !configuredPath.isEmpty {
            candidates = [URL(fileURLWithPath: expandTilde(configuredPath))]
        } else {
            candidates = candidateEnvironmentPaths(configuredPath: nil)
        }
        var firstWithPython: RuntimeInfo?
        var fallbackWithoutPython: RuntimeInfo?
        for envPath in candidates {
            if let info = await validateEnvironment(at: envPath) {
                var found = info
                found.checkedPaths = candidates.map(\.path)
                if found.pythonPath != nil {
                    if found.executable(for: kind) != nil {
                        logger.info("Found MLX runtime for \(kind.displayName, privacy: .public) at \(envPath.path, privacy: .public)")
                        return found
                    }
                    if firstWithPython == nil {
                        firstWithPython = found
                    }
                } else if fallbackWithoutPython == nil {
                    fallbackWithoutPython = found
                }
            }
        }
        if let firstWithPython {
            return firstWithPython
        }
        if let fallback = fallbackWithoutPython {
            logger.info("Found MLX runtime without Python at \(fallback.environmentPath?.path ?? "unknown", privacy: .public)")
            return fallback
        }
        if let configuredPath, !configuredPath.isEmpty {
            let url = URL(fileURLWithPath: expandTilde(configuredPath))
            return RuntimeInfo(
                pythonPath: nil,
                environmentPath: url,
                mlxLMVersion: nil,
                mlxLMExecutablePath: nil,
                mlxVLMExecutablePath: nil,
                isValid: false,
                statusMessage: "Configured environment is missing mlx_lm.server or mlx_vlm.server: \(url.path)",
                checkedPaths: candidates.map(\.path)
            )
        }
        return RuntimeInfo(
            pythonPath: nil,
            environmentPath: nil,
            mlxLMVersion: nil,
            mlxLMExecutablePath: nil,
            mlxVLMExecutablePath: nil,
            isValid: false,
            statusMessage: "MLX runtime not found. Set a Python environment path containing bin/mlx_lm.server or bin/mlx_vlm.server.",
            checkedPaths: candidates.map(\.path)
        )
    }

    private func discoverStrataRuntime(configuredPath: String?) async -> RuntimeInfo {
        var candidates: [URL] = []
        if let configuredPath, !configuredPath.isEmpty {
            candidates.append(URL(fileURLWithPath: expandTilde(configuredPath)))
        }
        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for component in pathEnv.split(separator: ":") {
            candidates.append(URL(fileURLWithPath: String(component)))
        }
        let home = fileManager.homeDirectoryForCurrentUser
        candidates.append(contentsOf: [
            home.appendingPathComponent(".local/bin"),
            URL(fileURLWithPath: "/usr/local/bin"),
            URL(fileURLWithPath: "/opt/homebrew/bin"),
            URL(fileURLWithPath: "/usr/bin"),
        ])

        var seen = Set<String>()
        let unique = candidates.filter { url in
            let path = url.standardizedFileURL.path
            if seen.contains(path) { return false }
            seen.insert(path)
            var isDir: ObjCBool = false
            return fileManager.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        }

        var foundBinary: URL?
        let checked: [String] = unique.map(\.path)
        for dir in unique {
            let bin = dir.appendingPathComponent("strata")
            if fileManager.isExecutableFile(atPath: bin.path) {
                foundBinary = bin
                break
            }
            if let contents = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for sub in contents where sub.hasDirectoryPath {
                    let subBin = sub.appendingPathComponent("bin/strata")
                    if fileManager.isExecutableFile(atPath: subBin.path) {
                        foundBinary = subBin
                        break
                    }
                }
                if foundBinary != nil { break }
            }
        }

        guard let binary = foundBinary else {
            if let configuredPath, !configuredPath.isEmpty {
                let url = URL(fileURLWithPath: expandTilde(configuredPath))
                return RuntimeInfo(
                    pythonPath: nil,
                    environmentPath: url,
                    mlxLMVersion: nil,
                    mlxLMExecutablePath: nil,
                    mlxVLMExecutablePath: nil,
                    strataExecutablePath: nil,
                    version: nil,
                    isValid: false,
                    statusMessage: "strata not found at \(url.path)",
                    checkedPaths: checked
                )
            }
            return RuntimeInfo(
                pythonPath: nil,
                environmentPath: nil,
                mlxLMVersion: nil,
                mlxLMExecutablePath: nil,
                mlxVLMExecutablePath: nil,
                strataExecutablePath: nil,
                version: nil,
                isValid: false,
                statusMessage: "strata not found. Install Strata or set a runtime path containing the strata executable.",
                checkedPaths: checked
            )
        }

        let envPath = binary.deletingLastPathComponent()
        let version = await strataVersion(binary: binary)
        return RuntimeInfo(
            pythonPath: nil,
            environmentPath: envPath,
            mlxLMVersion: nil,
            mlxLMExecutablePath: nil,
            mlxVLMExecutablePath: nil,
            strataExecutablePath: binary,
            version: version,
            isValid: true,
            statusMessage: version.map { "Strata ready · strata \($0)" } ?? "Strata ready",
            checkedPaths: checked
        )
    }

    private func discoverLookAtMyQuantRuntime(configuredPath: String?) async -> RuntimeInfo {
        var candidates: [URL] = []
        if let configuredPath, !configuredPath.isEmpty {
            let url = URL(fileURLWithPath: expandTilde(configuredPath))
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                candidates.append(url.appendingPathComponent("bin/lamq"))
                candidates.append(url.appendingPathComponent("lamq"))
            } else {
                candidates.append(url)
            }
        } else {
            let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
            for component in pathEnv.split(separator: ":") {
                candidates.append(URL(fileURLWithPath: String(component)).appendingPathComponent("lamq"))
            }
            let home = fileManager.homeDirectoryForCurrentUser
            candidates.append(home.appendingPathComponent(".local/bin/lamq"))
            candidates.append(home.appendingPathComponent(".local/share/uv/tools/lookatmyquant/bin/lamq"))
            candidates.append(URL(fileURLWithPath: "/opt/homebrew/bin/lamq"))
            candidates.append(URL(fileURLWithPath: "/usr/local/bin/lamq"))
        }

        var seen = Set<String>()
        let unique = candidates.filter { url in
            let path = url.standardizedFileURL.path
            if seen.contains(path) { return false }
            seen.insert(path)
            return true
        }
        let checked = unique.map(\.path)
        guard let binary = unique.first(where: { fileManager.isExecutableFile(atPath: $0.path) }) else {
            let message: String
            if let configuredPath, !configuredPath.isEmpty {
                message = "lamq not found at \(URL(fileURLWithPath: expandTilde(configuredPath)).path)"
            } else {
                message = "LookAtMyQuant runtime not found. Install LookAtMyQuant or set a runtime path containing the lamq executable."
            }
            return RuntimeInfo(
                pythonPath: nil,
                environmentPath: nil,
                mlxLMVersion: nil,
                mlxLMExecutablePath: nil,
                mlxVLMExecutablePath: nil,
                strataExecutablePath: nil,
                version: nil,
                isValid: false,
                statusMessage: message,
                checkedPaths: checked
            )
        }

        let resolvedBinary = binary.resolvingSymlinksInPath()
        let realBin = resolvedBinary.deletingLastPathComponent()
        let environment = realBin.deletingLastPathComponent()
        let python = [
            realBin.appendingPathComponent("python"),
            realBin.appendingPathComponent("python3"),
        ].first { fileManager.isExecutableFile(atPath: $0.path) }
        let version: String?
        if let python {
            version = await packageVersion("lookatmyquant", python: python, environment: environment)
        } else {
            version = nil
        }
        return RuntimeInfo(
            pythonPath: python,
            environmentPath: environment,
            mlxLMVersion: nil,
            mlxLMExecutablePath: nil,
            mlxVLMExecutablePath: nil,
            lookAtMyQuantExecutablePath: binary,
            strataExecutablePath: nil,
            version: version,
            isValid: true,
            statusMessage: version.map { "LookAtMyQuant ready · lamq \($0)" } ?? "LookAtMyQuant ready",
            checkedPaths: checked
        )
    }

    private func packageVersion(_ package: String, python: URL, environment: URL) async -> String? {
        let script = "from importlib.metadata import version; print(version('\(package)'))"
        guard let output = await runPython(python, arguments: ["-c", script], environment: environment) else { return nil }
        let version = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return version.isEmpty ? nil : version
    }

    private func strataVersion(binary: URL) async -> String? {
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--version"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return nil
        }
        return await withCheckedContinuation { continuation in
            process.terminationHandler = { proc in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: (proc.terminationStatus == 0 && !(output?.isEmpty ?? true)) ? output : nil)
            }
        }
    }

    func validateEnvironment(at path: URL) async -> RuntimeInfo? {
        let expanded = URL(fileURLWithPath: expandTilde(path.path))
        let lmExecutable = expanded.appendingPathComponent("bin/mlx_lm.server")
        let vlmExecutable = expanded.appendingPathComponent("bin/mlx_vlm.server")
        let hasLM = fileManager.isExecutableFile(atPath: lmExecutable.path)
        let hasVLM = fileManager.isExecutableFile(atPath: vlmExecutable.path)
        guard hasLM || hasVLM else { return nil }

        let pythonPath = await resolvePythonPath(in: expanded)
        let mlxLMVersion = hasLM ? await detectVersion(package: "mlx-lm", python: pythonPath, environment: expanded) : nil
        let mlxVLMVersion = hasVLM ? await detectVersion(package: "mlx-vlm", python: pythonPath, environment: expanded) : nil
        let statusParts = [
            hasLM ? "mlx_lm.server" : nil,
            hasVLM ? "mlx_vlm.server" : nil,
        ].compactMap { $0 }
        let statusMessage = statusParts.isEmpty ? "MLX runtime installed" : "Found \(statusParts.joined(separator: ", "))"

        return RuntimeInfo(
            pythonPath: pythonPath,
            environmentPath: expanded,
            mlxLMVersion: mlxLMVersion,
            mlxVLMVersion: mlxVLMVersion,
            mlxLMExecutablePath: hasLM ? lmExecutable : nil,
            mlxVLMExecutablePath: hasVLM ? vlmExecutable : nil,
            isValid: true,
            statusMessage: statusMessage,
            checkedPaths: [expanded.path]
        )
    }

    private func resolvePythonPath(in environment: URL) async -> URL? {
        let bin = environment.appendingPathComponent("bin")
        let python = bin.appendingPathComponent("python")
        let python3 = bin.appendingPathComponent("python3")
        if fileManager.isExecutableFile(atPath: python.path) { return python }
        if fileManager.isExecutableFile(atPath: python3.path) { return python3 }

        // Follow symlinks from server executables to find the real env (uv tool installs).
        for name in ["mlx_lm.server", "mlx_vlm.server"] {
            let executable = bin.appendingPathComponent(name)
            guard fileManager.fileExists(atPath: executable.path) else { continue }
            let resolved = executable.resolvingSymlinksInPath()
            // resolved is like /.../uv/tools/mlx-lm/bin/mlx_lm.server -> bin/.. is the env
            let realBin = resolved.deletingLastPathComponent()
            let realPython = realBin.appendingPathComponent("python")
            let realPython3 = realBin.appendingPathComponent("python3")
            if fileManager.isExecutableFile(atPath: realPython.path) { return realPython }
            if fileManager.isExecutableFile(atPath: realPython3.path) { return realPython3 }
        }

        return nil
    }

    private func candidateEnvironmentPaths(configuredPath: String?) -> [URL] {
        var paths: [URL] = []
        let home = fileManager.homeDirectoryForCurrentUser

        if let configuredPath, !configuredPath.isEmpty {
            paths.append(URL(fileURLWithPath: expandTilde(configuredPath)))
        }

        if let virtualEnv = ProcessInfo.processInfo.environment["VIRTUAL_ENV"], !virtualEnv.isEmpty {
            paths.append(URL(fileURLWithPath: expandTilde(virtualEnv)))
        }

        let common = [
            home.appendingPathComponent(".venv"),
            home.appendingPathComponent("venv"),
            home.appendingPathComponent(".local"),
            home.appendingPathComponent(".virtualenvs/mlx"),
            home.appendingPathComponent(".local/pipx/venvs/mlx-lm"),
            home.appendingPathComponent(".local/share/uv/tools/mlx-lm"),
            home.appendingPathComponent("miniconda3"),
            home.appendingPathComponent("miniforge3"),
            home.appendingPathComponent("anaconda3"),
            home.appendingPathComponent("opt/miniconda3"),
            home.appendingPathComponent("opt/anaconda3"),
            home.appendingPathComponent("opt/miniforge3"),
            URL(fileURLWithPath: "/opt/homebrew/anaconda3"),
            URL(fileURLWithPath: "/opt/homebrew/miniconda3"),
            URL(fileURLWithPath: "/opt/homebrew/Caskroom/miniforge/base"),
        ]
        paths.append(contentsOf: common)

        // Probe PATH for mlx_lm.server and infer env root (bin/..).
        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for component in pathEnv.split(separator: ":") {
            let bin = URL(fileURLWithPath: String(component))
            let hasExecutable = fileManager.isExecutableFile(atPath: bin.appendingPathComponent("mlx_lm.server").path)
                || fileManager.isExecutableFile(atPath: bin.appendingPathComponent("mlx_vlm.server").path)
            if hasExecutable {
                let envRoot = bin.deletingLastPathComponent()
                // If this is a uv-managed env, add the actual tools directory instead
                let uvTools = home.appendingPathComponent(".local/share/uv/tools")
                if fileManager.fileExists(atPath: uvTools.path) {
                    if let contents = try? fileManager.contentsOfDirectory(at: uvTools, includingPropertiesForKeys: nil) {
                        for toolDir in contents where toolDir.hasDirectoryPath {
                            let toolBin = toolDir.appendingPathComponent("bin")
                            if fileManager.isExecutableFile(atPath: toolBin.appendingPathComponent("mlx_lm.server").path)
                                || fileManager.isExecutableFile(atPath: toolBin.appendingPathComponent("mlx_vlm.server").path) {
                                paths.append(toolDir)
                            }
                        }
                    }
                }
                paths.append(envRoot)
            }
        }

        var seen = Set<String>()
        return paths.filter { url in
            let path = url.standardizedFileURL.path
            if seen.contains(path) { return false }
            seen.insert(path)
            var isDir: ObjCBool = false
            return fileManager.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        }
    }

    private func detectVersion(package: String, python: URL?, environment: URL) async -> String? {
        guard let python else { return nil }
        if let version = await versionFromImportlib(package: package, python: python, environment: environment) {
            return version
        }
        if let version = await versionFromPip(package: package, python: python, environment: environment) {
            return version
        }
        return nil
    }

    private func versionFromImportlib(package: String, python: URL, environment: URL) async -> String? {
        let script = "from importlib.metadata import version; print(version('\(package)'))"
        guard let output = await runPython(python, arguments: ["-c", script], environment: environment) else { return nil }
        let version = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return version.isEmpty ? nil : version
    }

    private func versionFromPip(package: String, python: URL, environment: URL) async -> String? {
        guard let output = await runPython(python, arguments: ["-m", "pip", "show", package], environment: environment) else { return nil }
        for line in output.split(separator: "\n") {
            let text = String(line).trimmingCharacters(in: .whitespaces)
            if text.lowercased().hasPrefix("version:") {
                return text.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private func runPython(_ python: URL, arguments: [String], environment: URL) async -> String? {
        let process = Process()
        process.executableURL = python
        process.arguments = arguments
        process.environment = processEnvironment(for: environment)

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
        } catch {
            logger.debug("Failed to run python process: \(error.localizedDescription, privacy: .public)")
            return nil
        }

        return await withCheckedContinuation { continuation in
            process.terminationHandler = { proc in
                guard proc.terminationStatus == 0 else {
                    continuation.resume(returning: nil)
                    return
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: String(data: data, encoding: .utf8))
            }
        }
    }

    func processEnvironment(for environment: URL?) -> [String: String] {
        var env = Foundation.ProcessInfo.processInfo.environment
        guard let environment else { return env }
        let bin = environment.appendingPathComponent("bin").path
        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "\(bin):\(existingPath)"
        env["VIRTUAL_ENV"] = environment.path
        env["PYTHONUNBUFFERED"] = "1"
        return env
    }

    private func expandTilde(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }
}
