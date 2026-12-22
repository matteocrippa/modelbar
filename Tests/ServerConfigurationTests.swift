import XCTest
@testable import ModelBar

final class ServerConfigurationTests: XCTestCase {
    func testDefaultConfigurationValues() {
        let config = ServerConfiguration.default
        XCTAssertEqual(config.serverKind, .mlxLM)
        XCTAssertEqual(config.host, "127.0.0.1")
        XCTAssertEqual(config.port, 8080)
        XCTAssertEqual(config.gateway, GatewayProfile(host: "127.0.0.1", port: 8080, apiKey: nil))
        XCTAssertNil(config.apiKey)
        XCTAssertTrue(config.stopServerOnQuit)
        XCTAssertTrue(config.additionalArguments.isEmpty)
        XCTAssertTrue(config.manualModels.isEmpty)
        XCTAssertTrue(config.removedModelIdentifiers.isEmpty)
    }

    func testCodableRoundTrip() throws {
        var config = ServerConfiguration.default
        config.serverKind = .mlxVLM
        config.host = "127.0.0.1"
        config.port = 9001
        config.apiKey = "shared_key"
        config.selectedModelIdentifier = "mlx-community/Qwen2.5-VL-3B-Instruct-4bit"
        config.maxTokens = 2048
        config.additionalArguments = ["--max-kv-size", "32768"]
        config.updateProfile(for: .mlxLM) {
            $0.selectedModelIdentifier = "mlx-community/Qwen3-8B-4bit"
            $0.additionalArguments = ["--kv-bits", "4"]
        }
        config.manualModels = [
            ModelDescriptor(name: "Manual", identifier: "foo/bar", source: .manual)
        ]
        config.removedModelIdentifiers = ["mlx-community/Qwen3-8B-4bit"]

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ServerConfiguration.self, from: data)
        XCTAssertEqual(decoded.gateway, config.gateway)
        XCTAssertEqual(decoded.apiKey, "shared_key")
        XCTAssertEqual(decoded.manualModels, config.manualModels)
        XCTAssertEqual(decoded.profiles[.mlxLM]?.additionalArguments, ["--kv-bits", "4"])
        XCTAssertEqual(decoded.profiles[.mlxLM]?.selectedModelIdentifier, "mlx-community/Qwen3-8B-4bit")
    }

    func testDecodeMissingFieldsUsesDefaults() throws {
        let json = #"{"host":"127.0.0.1","port":8080}"#
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(ServerConfiguration.self, from: data)
        XCTAssertEqual(decoded.serverKind, .mlxLM)
        XCTAssertEqual(decoded.host, "127.0.0.1")
        XCTAssertEqual(decoded.port, 8080)
        XCTAssertEqual(decoded.gateway.port, 8080)
        XCTAssertTrue(decoded.stopServerOnQuit)
        XCTAssertTrue(decoded.manualModels.isEmpty)
        XCTAssertTrue(decoded.removedModelIdentifiers.isEmpty)
    }

    func testLegacyPerProfileConfigMigratesIntoSharedGateway() throws {
        let json = """
        {
          "host": "127.0.0.1",
          "port": 9090,
          "serverKind": "mlx-vlm",
          "profiles": [
            "mlx-vlm",
            {
              "host": "127.0.0.1",
              "port": 9090,
              "apiKey": "legacy_key",
              "selectedModelIdentifier": "mlx-community/Qwen-VL-4bit",
              "maxTokens": 1024,
              "additionalArguments": ["--kv-bits", "4"],
              "memoryMode": "balanced"
            },
            "strata",
            {
              "host": "0.0.0.0",
              "port": 8099,
              "selectedModelIdentifier": "strata-engine/Qwen4"
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(ServerConfiguration.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.gateway, GatewayProfile(host: "127.0.0.1", port: 9090, apiKey: "legacy_key"))
        XCTAssertEqual(decoded.profiles[.mlxVLM]?.selectedModelIdentifier, "mlx-community/Qwen-VL-4bit")
        XCTAssertEqual(decoded.profiles[.mlxVLM]?.maxTokens, 1024)
        XCTAssertEqual(decoded.profiles[.mlxVLM]?.additionalArguments, ["--kv-bits", "4"])
        XCTAssertEqual(decoded.profiles[.mlxVLM]?.memoryMode, .balanced)
        XCTAssertEqual(decoded.profiles[.strata]?.selectedModelIdentifier, "strata-engine/Qwen4")
    }

    func testProfilesKeepIndependentRuntimeOptions() {
        var config = ServerConfiguration.default
        config.serverKind = .mlxLM
        config.maxTokens = 1024
        config.additionalArguments = ["--kv-bits", "4"]
        config.selectedModelIdentifier = "mlx-community/Qwen3-8B-4bit"

        config.serverKind = .mlxVLM
        config.maxTokens = 2048
        config.additionalArguments = ["--max-kv-size", "32768"]
        config.selectedModelIdentifier = "mlx-community/Qwen2.5-VL-3B-Instruct-4bit"

        XCTAssertEqual(config.profiles[.mlxLM]?.maxTokens, 1024)
        XCTAssertEqual(config.profiles[.mlxLM]?.additionalArguments, ["--kv-bits", "4"])
        XCTAssertEqual(config.profiles[.mlxVLM]?.maxTokens, 2048)
        XCTAssertEqual(config.profiles[.mlxVLM]?.additionalArguments, ["--max-kv-size", "32768"])
    }

    func testSharedAPIKeyRoundTrips() throws {
        var config = ServerConfiguration.default
        config.apiKey = "one_key_for_all"
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ServerConfiguration.self, from: data)
        XCTAssertEqual(decoded.apiKey, "one_key_for_all")
        XCTAssertEqual(decoded.gateway.apiKey, "one_key_for_all")
    }

    func testDecodeWithoutAPIKeyYieldsNil() throws {
        let json = #"{"host":"127.0.0.1","port":8080}"#
        let decoded = try JSONDecoder().decode(ServerConfiguration.self, from: Data(json.utf8))
        XCTAssertNil(decoded.apiKey)
    }

    func testSupportsAPIKeyPerServerKind() {
        XCTAssertTrue(ServerKind.mlxVLM.supportsAPIKey)
        XCTAssertTrue(ServerKind.lookAtMyQuant.supportsAPIKey)
        XCTAssertFalse(ServerKind.mlxLM.supportsAPIKey)
        XCTAssertFalse(ServerKind.strata.supportsAPIKey)
    }

    func testMemoryModeRoundTripsPerProfile() throws {
        var config = ServerConfiguration.default
        config.updateProfile(for: .mlxLM) { $0.memoryMode = .balanced }
        config.updateProfile(for: .strata) { $0.memoryMode = .max }

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ServerConfiguration.self, from: data)
        XCTAssertEqual(decoded.profiles[.mlxLM]?.memoryMode, .balanced)
        XCTAssertEqual(decoded.profiles[.strata]?.memoryMode, .max)
        XCTAssertNil(decoded.profiles[.mlxVLM]?.memoryMode)
        XCTAssertEqual(decoded.profiles[.mlxVLM]?.effectiveMemoryMode, .max)
    }

    func testDecodeWithoutMemoryModeDefaultsToMax() throws {
        let json = #"{"host":"127.0.0.1","port":8080}"#
        let decoded = try JSONDecoder().decode(ServerConfiguration.self, from: Data(json.utf8))
        XCTAssertNil(decoded.activeProfile.memoryMode)
        XCTAssertEqual(decoded.activeProfile.effectiveMemoryMode, .max)
    }

    func testSanitizedAdditionalArgumentsRemovesUnsupportedFlagsForMLXLM() {
        let args = ["--kv-bits", "4", "--max-kv-size", "32768", "--prompt-cache-size", "16"]
        let (sanitized, removed) = ServerConfiguration.sanitizedAdditionalArguments(args, for: .mlxLM)
        XCTAssertEqual(sanitized, ["--kv-bits", "4", "--prompt-cache-size", "16"])
        XCTAssertEqual(removed, ["--max-kv-size", "32768"])
    }

    func testSanitizedAdditionalArgumentsKeepsMaxKVSizeForMLXVLM() {
        let args = ["--kv-bits", "4", "--max-kv-size", "32768"]
        let (sanitized, removed) = ServerConfiguration.sanitizedAdditionalArguments(args, for: .mlxVLM)
        XCTAssertEqual(sanitized, args)
        XCTAssertTrue(removed.isEmpty)
    }

    func testResolvedRuntimeFollowsModelModality() {
        let vision = ModelDescriptor(name: "VL", identifier: "mlx-community/Qwen-VL-4bit", source: .discovered, modality: .vision)
        let text = ModelDescriptor(name: "LM", identifier: "mlx-community/Qwen3-8B-4bit", source: .discovered, modality: .text)
        let unknown = ModelDescriptor(name: "Manual", identifier: "foo/bar", source: .manual)

        XCTAssertEqual(ServerKind.resolvedRuntime(for: vision), .mlxVLM)
        XCTAssertEqual(ServerKind.resolvedRuntime(for: text), .mlxLM)
        // Unknown modality (manual ID / not yet scanned) keeps the current runtime.
        XCTAssertNil(ServerKind.resolvedRuntime(for: unknown))
    }

    func testResolvedRuntimeFollowsTaggedRuntimeKind() {
        let lookAtMyQuant = ModelDescriptor(
            name: "Qwen4",
            identifier: "shinmegamiboson/Qwen4-35B-A3B-LookAtMyQuant-14.0GB",
            source: .discovered,
            modality: .text,
            runtimeKind: .lookAtMyQuant
        )
        let strata = ModelDescriptor(
            name: "Qwen4 Strata",
            identifier: "strata-engine/Qwen4-35B-A3B-Strata",
            source: .discovered,
            modality: .text,
            runtimeKind: .strata
        )
        let standard = ModelDescriptor(name: "Qwen3 8B", identifier: "mlx-community/Qwen3-8B-4bit", source: .discovered, modality: .text)

        XCTAssertEqual(ServerKind.resolvedRuntime(for: lookAtMyQuant), .lookAtMyQuant)
        XCTAssertEqual(ServerKind.resolvedRuntime(for: strata), .strata)
        XCTAssertEqual(ServerKind.resolvedRuntime(for: standard), .mlxLM)
    }

    func testRuntimePathIsStoredPerProfile() throws {
        var config = ServerConfiguration.default
        config.updateProfile(for: .lookAtMyQuant) { $0.runtimePath = "/Users/me/lamq" }
        config.updateProfile(for: .strata) { $0.runtimePath = "/Users/me/strata" }
        config.serverKind = .strata

        let decoded = try JSONDecoder().decode(ServerConfiguration.self, from: try JSONEncoder().encode(config))
        XCTAssertEqual(decoded.runtimePath(for: .lookAtMyQuant), "/Users/me/lamq")
        XCTAssertEqual(decoded.runtimePath(for: .strata), "/Users/me/strata")
        XCTAssertNil(decoded.runtimePath(for: .mlxLM))
    }

    func testLegacyFlatRuntimePathMigratesToMLXProfiles() throws {
        let json = """
        {
          "serverKind": "mlx-lm",
          "pythonEnvironmentPath": "/Users/me/mlx-venv",
          "profiles": ["mlx-lm", {}]
        }
        """
        let decoded = try JSONDecoder().decode(ServerConfiguration.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.runtimePath(for: .mlxLM), "/Users/me/mlx-venv")
        XCTAssertEqual(decoded.runtimePath(for: .mlxVLM), "/Users/me/mlx-venv")
        XCTAssertNil(decoded.runtimePath(for: .strata))
    }

    func testAllHFSearchSourcesCoverEveryRuntime() {
        let sources = ServerKind.allHFSearchSources
        XCTAssertTrue(sources.contains(.author("mlx-community")))
        XCTAssertTrue(sources.contains(.author("shinmegamiboson")))
        XCTAssertTrue(sources.contains(.tag("lookatmyquant")))
        XCTAssertTrue(sources.contains(.author("strata-engine")))
        XCTAssertEqual(Set(sources.map { "\($0)" }).count, sources.count)
    }
}
