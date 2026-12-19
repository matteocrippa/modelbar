import XCTest
@testable import ModelBar

final class StrataDiscoveryTests: XCTestCase {
    private var previousHFHome: String?

    override func setUp() {
        super.setUp()
        previousHFHome = ProcessInfo.processInfo.environment["HF_HOME"]
    }

    override func tearDown() {
        setenv("HF_HOME", previousHFHome ?? "", 1)
        if previousHFHome == nil {
            unsetenv("HF_HOME")
        }
        super.tearDown()
    }

    func testStrataScanFindsRepoEvenWhenMLXScanCachedItAsUnusable() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let snapshot = temp.appendingPathComponent("hub/models--strata-engine--Qwen4-35B-A3B-Strata/snapshots/abc123")
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data().write(to: snapshot.appendingPathComponent("Qwen4-35B-A3B-Balanced.strata"))
        let refsDir = temp.appendingPathComponent("hub/models--strata-engine--Qwen4-35B-A3B-Strata/refs")
        try fm.createDirectory(at: refsDir, withIntermediateDirectories: true)
        try "abc123".write(to: refsDir.appendingPathComponent("main"), atomically: true, encoding: .utf8)
        setenv("HF_HOME", temp.path, 1)

        let service = ModelDiscoveryService(fileManager: fm)

        // The MLX scan runs first and caches this repo as unusable (no config.json).
        let mlxModels = await service.discoverModels(customCachePath: nil, kind: .mlxLM)
        XCTAssertTrue(mlxModels.isEmpty)

        // The Strata scan must not trust that cached verdict, and must not
        // report the same repo twice.
        let strataModels = await service.discoverModels(customCachePath: nil, kind: .strata)
        XCTAssertEqual(strataModels.count, 1)
        XCTAssertEqual(strataModels.first?.identifier, "strata-engine/Qwen4-35B-A3B-Strata")
    }
}
