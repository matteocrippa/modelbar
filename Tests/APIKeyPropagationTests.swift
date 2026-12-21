import XCTest
@testable import ModelBar

final class APIKeyPropagationTests: XCTestCase {
    func testSharedKeyAppliesToEveryRuntime() {
        var config = ServerConfiguration.default
        config.apiKey = "modelbar_test"

        config.serverKind = .mlxVLM
        XCTAssertEqual(ServerCoordinator.effectiveAPIKey(for: config), "modelbar_test")
        XCTAssertEqual(ServerCoordinator.apiKeyEnvironment(for: config), ["MLX_VLM_SERVER_API_KEY": "modelbar_test"])

        config.serverKind = .mlxLM
        XCTAssertEqual(ServerCoordinator.effectiveAPIKey(for: config), "modelbar_test")
        XCTAssertTrue(ServerCoordinator.apiKeyEnvironment(for: config).isEmpty)

        config.serverKind = .lookAtMyQuant
        XCTAssertEqual(ServerCoordinator.effectiveAPIKey(for: config), "modelbar_test")
        XCTAssertEqual(ServerCoordinator.apiKeyEnvironment(for: config), ["LAMQ_API_KEY": "modelbar_test"])

        config.serverKind = .strata
        XCTAssertEqual(ServerCoordinator.effectiveAPIKey(for: config), "modelbar_test")
        XCTAssertTrue(ServerCoordinator.apiKeyEnvironment(for: config).isEmpty)
    }

    func testBlankKeyIsIgnored() {
        var config = ServerConfiguration.default
        config.serverKind = .mlxVLM
        config.apiKey = "   "
        XCTAssertNil(ServerCoordinator.effectiveAPIKey(for: config))
        XCTAssertTrue(ServerCoordinator.apiKeyEnvironment(for: config).isEmpty)
    }
}
