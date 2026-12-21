import XCTest
@testable import ModelBar

final class APIKeyPropagationTests: XCTestCase {
    func testEffectiveKeyOnlyForSupportedRuntime() {
        var config = ServerConfiguration.default
        config.serverKind = .mlxVLM
        config.apiKey = "modelbar_test"

        XCTAssertEqual(ServerCoordinator.effectiveAPIKey(for: config), "modelbar_test")
        XCTAssertEqual(ServerCoordinator.apiKeyEnvironment(for: config), ["MLX_VLM_SERVER_API_KEY": "modelbar_test"])

        config.serverKind = .mlxLM
        XCTAssertNil(ServerCoordinator.effectiveAPIKey(for: config))
        XCTAssertTrue(ServerCoordinator.apiKeyEnvironment(for: config).isEmpty)

        config.serverKind = .lookAtMyQuant
        config.apiKey = "modelbar_test"
        XCTAssertEqual(ServerCoordinator.effectiveAPIKey(for: config), "modelbar_test")
        XCTAssertEqual(ServerCoordinator.apiKeyEnvironment(for: config), ["LAMQ_API_KEY": "modelbar_test"])
    }

    func testBlankKeyIsIgnored() {
        var config = ServerConfiguration.default
        config.serverKind = .mlxVLM
        config.apiKey = "   "
        XCTAssertNil(ServerCoordinator.effectiveAPIKey(for: config))
        XCTAssertTrue(ServerCoordinator.apiKeyEnvironment(for: config).isEmpty)
    }
}
