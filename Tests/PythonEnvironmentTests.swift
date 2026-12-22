import XCTest
@testable import ModelBar

final class PythonEnvironmentTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    private func makeExecutable(_ relativePath: String, contents: String) throws -> URL {
        let url = tempRoot.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func makeEnvironment(name: String, executables: [String]) throws -> URL {
        let env = tempRoot.appendingPathComponent(name)
        for executable in executables {
            _ = try makeExecutable("\(name)/bin/\(executable)", contents: "#!/bin/sh\nexit 0\n")
        }
        _ = try makeExecutable("\(name)/bin/python3", contents: "#!/bin/sh\necho 0.29.1\n")
        return env
    }

    func testValidateEnvironmentRejectsDirectoryWithoutServerExecutables() async throws {
        let env = try makeEnvironment(name: "empty-env", executables: [])
        let service = PythonEnvironmentService()
        let info = await service.validateEnvironment(at: env)
        XCTAssertNil(info)
    }

    func testValidateEnvironmentDetectsLMExecutableAndVersion() async throws {
        let env = try makeEnvironment(name: "lm-env", executables: ["mlx_lm.server"])
        let service = PythonEnvironmentService()
        let info = await service.validateEnvironment(at: env)
        let unwrapped = try XCTUnwrap(info)
        XCTAssertTrue(unwrapped.isValid)
        XCTAssertNotNil(unwrapped.mlxLMExecutablePath)
        XCTAssertNil(unwrapped.mlxVLMExecutablePath)
        XCTAssertEqual(unwrapped.mlxLMVersion, "0.29.1")
        XCTAssertNotNil(unwrapped.pythonPath)
    }

    func testValidateEnvironmentDetectsBothMLXVersions() async throws {
        let env = try makeEnvironment(name: "both-env", executables: ["mlx_lm.server", "mlx_vlm.server"])
        let service = PythonEnvironmentService()
        let found = await service.validateEnvironment(at: env)
        let info = try XCTUnwrap(found)
        XCTAssertEqual(info.mlxLMVersion, "0.29.1")
        XCTAssertEqual(info.mlxVLMVersion, "0.29.1")
        XCTAssertEqual(info.installedVersion(for: .mlxLM), "0.29.1")
        XCTAssertEqual(info.installedVersion(for: .mlxVLM), "0.29.1")
    }

    func testDiscoverRuntimeMatchesRequestedServerKind() async throws {
        let env = try makeEnvironment(name: "vlm-env", executables: ["mlx_vlm.server"])
        let service = PythonEnvironmentService()

        let vlmInfo = await service.discoverRuntime(configuredPath: env.path, for: .mlxVLM)
        XCTAssertNotNil(vlmInfo.executable(for: .mlxVLM))
    }

    func testDiscoverLookAtMyQuantRuntimeFindsLamqAndVersion() async throws {
        let env = tempRoot.appendingPathComponent("lamq-env")
        _ = try makeExecutable("lamq-env/bin/lamq", contents: "#!/bin/sh\nexit 0\n")
        _ = try makeExecutable("lamq-env/bin/python3", contents: "#!/bin/sh\necho 0.8.11\n")
        let service = PythonEnvironmentService()
        let info = await service.discoverRuntime(configuredPath: env.path, for: .lookAtMyQuant)

        XCTAssertNotNil(info.executable(for: .lookAtMyQuant))
        XCTAssertTrue(info.isValid(for: .lookAtMyQuant))
        XCTAssertEqual(info.version, "0.8.11")
        XCTAssertEqual(info.pythonPath, env.appendingPathComponent("bin/python3"))
    }

    func testDiscoverLookAtMyQuantRuntimeMissingReportsPath() async throws {
        let env = tempRoot.appendingPathComponent("missing-lamq")
        try FileManager.default.createDirectory(at: env, withIntermediateDirectories: true)
        let service = PythonEnvironmentService()
        let info = await service.discoverRuntime(configuredPath: env.path, for: .lookAtMyQuant)

        XCTAssertFalse(info.isValid(for: .lookAtMyQuant))
        XCTAssertTrue(info.statusMessage.contains("lamq not found"))
    }

    func testProcessEnvironmentInjectsVirtualEnvAndPath() async throws {
        let env = try makeEnvironment(name: "path-env", executables: ["mlx_lm.server"])
        let service = PythonEnvironmentService()
        let processEnv = await service.processEnvironment(for: env)
        XCTAssertEqual(processEnv["VIRTUAL_ENV"], env.path)
        XCTAssertTrue(processEnv["PATH"]?.hasPrefix(env.appendingPathComponent("bin").path) ?? false)
        XCTAssertEqual(processEnv["PYTHONUNBUFFERED"], "1")
    }
}
