import XCTest
@testable import ModelBar

final class ServerLaunchArgumentsTests: XCTestCase {
    private let model = ModelDescriptor(
        name: "Qwen3 8B",
        identifier: "mlx-community/Qwen3-8B-4bit",
        localPath: URL(fileURLWithPath: "/models/qwen3-8b"),
        source: .discovered
    )

    private func configuration(kind: ServerKind, mode: MemoryMode) -> ServerConfiguration {
        var config = ServerConfiguration.default
        config.serverKind = kind
        config.updateProfile(for: kind) { $0.memoryMode = mode }
        return config
    }

    func testStrataBalancedAsksTheEngineToLeaveMemoryFree() throws {
        let args = ServerCoordinator.serverArguments(
            configuration: configuration(kind: .strata, mode: .balanced),
            model: model
        )
        let setIndex = try XCTUnwrap(args.firstIndex(of: "--set"))
        XCTAssertEqual(Array(args[setIndex..<setIndex + 2]), ["--set", "STRATA_METAL_LEAVE_SHARE=0.25"])
    }

    func testStrataMaxAddsNoMemorySetting() {
        let args = ServerCoordinator.serverArguments(
            configuration: configuration(kind: .strata, mode: .max),
            model: model
        )
        XCTAssertFalse(args.contains("--set"))
        XCTAssertFalse(args.contains("STRATA_METAL_LEAVE_SHARE=0.25"))
    }

    func testUserArgumentsComeAfterTheBalancedSetting() {
        var config = configuration(kind: .strata, mode: .balanced)
        config.updateProfile(for: .strata) { $0.additionalArguments = ["--set", "STRATA_METAL_LEAVE_SHARE=0.5"] }
        let args = ServerCoordinator.serverArguments(configuration: config, model: model)
        let overrideIndex = args.firstIndex(of: "STRATA_METAL_LEAVE_SHARE=0.5")!
        let balancedIndex = args.firstIndex(of: "STRATA_METAL_LEAVE_SHARE=0.25")!
        XCTAssertGreaterThan(overrideIndex, balancedIndex)
    }

    func testMLXArgumentsDoNotChangeWithTheMemoryMode() {
        for kind in [ServerKind.mlxLM, .mlxVLM, .lookAtMyQuant] {
            let balanced = ServerCoordinator.serverArguments(configuration: configuration(kind: kind, mode: .balanced), model: model)
            let max = ServerCoordinator.serverArguments(configuration: configuration(kind: kind, mode: .max), model: model)
            XCTAssertEqual(balanced, max)
            XCTAssertFalse(balanced.contains("--set"))
        }
    }

    func testLookAtMyQuantServesTheLocalModelFolder() {
        var config = configuration(kind: .lookAtMyQuant, mode: .max)
        config.updateProfile(for: .lookAtMyQuant) { $0.additionalArguments = ["--reasoning-effort", "medium"] }
        let args = ServerCoordinator.serverArguments(configuration: config, model: model, backendPort: 19000)
        XCTAssertEqual(Array(args.prefix(6)), [
            "serve", "/models/qwen3-8b", "--host", "127.0.0.1", "--port", "19000",
        ])
        XCTAssertEqual(Array(args.suffix(2)), ["--reasoning-effort", "medium"])
    }

    func testBackendsBindInternalLoopbackPortNotGatewayPort() throws {
        for kind in [ServerKind.mlxLM, .mlxVLM, .lookAtMyQuant] {
            let config = configuration(kind: kind, mode: .max)
            let args = ServerCoordinator.serverArguments(configuration: config, model: model, backendPort: 19001)
            let hostIndex = try XCTUnwrap(args.firstIndex(of: "--host"))
            let portIndex = try XCTUnwrap(args.firstIndex(of: "--port"))
            XCTAssertEqual(args[hostIndex + 1], "127.0.0.1")
            XCTAssertEqual(args[portIndex + 1], "19001")
        }
        let strataArgs = ServerCoordinator.serverArguments(
            configuration: configuration(kind: .strata, mode: .max),
            model: model,
            backendPort: 19002
        )
        let portIndex = try XCTUnwrap(strataArgs.firstIndex(of: "--port"))
        XCTAssertEqual(strataArgs[portIndex + 1], "19002")
    }
}
