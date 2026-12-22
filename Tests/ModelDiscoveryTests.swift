import XCTest
@testable import ModelBar

final class ModelDiscoveryTests: XCTestCase {
    func testDiscoversMLXModelFromHFCacheFixture() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let hub = temp.appendingPathComponent("hub")
        let snapshot = hub.appendingPathComponent("models--mlx-community--Test-4bit/snapshots/abc123")
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)

        let config: [String: Any] = [
            "model_type": "llama",
            "quantization": ["bits": 4, "group_size": 64],
            "architectures": ["LlamaForCausalLM"]
        ]
        let configData = try JSONSerialization.data(withJSONObject: config)
        try configData.write(to: snapshot.appendingPathComponent("config.json"))
        try Data().write(to: snapshot.appendingPathComponent("model.safetensors"))
        let refsDir = hub.appendingPathComponent("models--mlx-community--Test-4bit/refs")
        try fm.createDirectory(at: refsDir, withIntermediateDirectories: true)
        try "abc123".write(to: refsDir.appendingPathComponent("main"), atomically: true, encoding: .utf8)

        let service = ModelDiscoveryService(fileManager: fm)
        let models = await service.discoverModels(customCachePath: hub.path)

        XCTAssertEqual(models.count, 1)
        XCTAssertEqual(models.first?.identifier, "mlx-community/Test-4bit")
        XCTAssertEqual(models.first?.source, .discovered)
        XCTAssertEqual(models.first?.quantization, "4-bit g64")
        XCTAssertEqual(models.first?.modality, .text)
        XCTAssertNil(models.first?.runtimeKind)
    }

    func testDetectsVisionModelAsVLMModality() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let hub = temp.appendingPathComponent("hub")
        let snapshot = hub.appendingPathComponent("models--mlx-community--Qwen-VL-4bit/snapshots/abc123")
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)

        let config: [String: Any] = [
            "model_type": "qwen3_5",
            "architectures": ["Qwen3_5ForConditionalGeneration"],
            "vision_config": ["hidden_size": 128],
            "quantization": ["bits": 4, "group_size": 64],
        ]
        try JSONSerialization.data(withJSONObject: config).write(to: snapshot.appendingPathComponent("config.json"))
        try Data().write(to: snapshot.appendingPathComponent("preprocessor_config.json"))
        try Data().write(to: snapshot.appendingPathComponent("model.safetensors"))
        let refsDir = hub.appendingPathComponent("models--mlx-community--Qwen-VL-4bit/refs")
        try fm.createDirectory(at: refsDir, withIntermediateDirectories: true)
        try "abc123".write(to: refsDir.appendingPathComponent("main"), atomically: true, encoding: .utf8)

        let service = ModelDiscoveryService(fileManager: fm)
        let models = await service.discoverModels(customCachePath: hub.path)

        XCTAssertEqual(models.count, 1)
        XCTAssertEqual(models.first?.identifier, "mlx-community/Qwen-VL-4bit")
        XCTAssertEqual(models.first?.modality, .vision)
        XCTAssertTrue(models.first?.isVisionModel ?? false)
    }

    func testVisionModalityDoesNotAffectStrataScan() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let strataDir = temp.appendingPathComponent("models")
        try fm.createDirectory(at: strataDir, withIntermediateDirectories: true)
        try Data().write(to: strataDir.appendingPathComponent("qwen.gguf"))

        let service = ModelDiscoveryService(fileManager: fm)
        let models = await service.discoverModels(customCachePath: strataDir.path, kind: .strata)

        XCTAssertEqual(models.count, 1)
        XCTAssertNil(models.first?.modality)
    }

    func testDiscoversStrataModelFromDirectory() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let strataDir = temp.appendingPathComponent("models")
        try fm.createDirectory(at: strataDir, withIntermediateDirectories: true)
        let modelFile = strataDir.appendingPathComponent("qwen.gguf")
        try Data().write(to: modelFile)

        let service = ModelDiscoveryService(fileManager: fm)
        let models = await service.discoverModels(customCachePath: strataDir.path, kind: .strata)

        XCTAssertEqual(models.count, 1)
        XCTAssertEqual(models.first?.name, "qwen")
        XCTAssertEqual(models.first?.runtimeKind, .strata)
    }

    func testDiscoversAllModelsAcrossRuntimes() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let hub = temp.appendingPathComponent("hub")

        let mlxSnapshot = hub.appendingPathComponent("models--mlx-community--Test-4bit/snapshots/abc123")
        try fm.createDirectory(at: mlxSnapshot, withIntermediateDirectories: true)
        let config: [String: Any] = ["model_type": "llama", "quantization": ["bits": 4, "group_size": 64]]
        try JSONSerialization.data(withJSONObject: config).write(to: mlxSnapshot.appendingPathComponent("config.json"))
        try Data().write(to: mlxSnapshot.appendingPathComponent("model.safetensors"))
        try fm.createDirectory(at: hub.appendingPathComponent("models--mlx-community--Test-4bit/refs"), withIntermediateDirectories: true)
        try "abc123".write(to: hub.appendingPathComponent("models--mlx-community--Test-4bit/refs/main"), atomically: true, encoding: .utf8)

        let strataSnapshot = hub.appendingPathComponent("models--strata-engine--Qwen4-Strata/snapshots/def456")
        try fm.createDirectory(at: strataSnapshot, withIntermediateDirectories: true)
        try Data().write(to: strataSnapshot.appendingPathComponent("model.safetensors"))
        try fm.createDirectory(at: hub.appendingPathComponent("models--strata-engine--Qwen4-Strata/refs"), withIntermediateDirectories: true)
        try "def456".write(to: hub.appendingPathComponent("models--strata-engine--Qwen4-Strata/refs/main"), atomically: true, encoding: .utf8)

        let service = ModelDiscoveryService(fileManager: fm)
        let models = await service.discoverAllModels(customCachePath: hub.path)

        XCTAssertEqual(models.count, 2)
        let mlxModel = try XCTUnwrap(models.first { $0.identifier == "mlx-community/Test-4bit" })
        XCTAssertNil(mlxModel.runtimeKind)
        XCTAssertEqual(mlxModel.modality, .text)
        let strataModel = try XCTUnwrap(models.first { $0.identifier == "strata-engine/Qwen4-Strata" })
        XCTAssertEqual(strataModel.runtimeKind, .strata)
    }

    func testDiscoversPackedLookAtMyQuantRepoFromManifest() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let hub = temp.appendingPathComponent("hub")
        let snapshot = hub.appendingPathComponent("models--shinmegamiboson--Sovereign-Inkling-2-Mini-12.8GB/snapshots/abc123")
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)

        let manifest: [String: Any] = ["format": "inkling2-packed-v1"]
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: snapshot.appendingPathComponent("manifest.json"))
        try Data().write(to: snapshot.appendingPathComponent("layer_00_packed.npz"))
        let refsDir = hub.appendingPathComponent("models--shinmegamiboson--Sovereign-Inkling-2-Mini-12.8GB/refs")
        try fm.createDirectory(at: refsDir, withIntermediateDirectories: true)
        try "abc123".write(to: refsDir.appendingPathComponent("main"), atomically: true, encoding: .utf8)

        let service = ModelDiscoveryService(fileManager: fm)
        let models = await service.discoverModels(customCachePath: hub.path, kind: .lookAtMyQuant)

        XCTAssertEqual(models.count, 1)
        XCTAssertEqual(models.first?.identifier, "shinmegamiboson/Sovereign-Inkling-2-Mini-12.8GB")
        XCTAssertEqual(models.first?.runtimeKind, .lookAtMyQuant)
        XCTAssertEqual(models.first?.modality, .text)
        XCTAssertEqual(models.first?.sizeBytes, 0)
    }

    func testDiscoversLookAtMyQuantRepoWithQuantizedConfig() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let hub = temp.appendingPathComponent("hub")
        let snapshot = hub.appendingPathComponent("models--shinmegamiboson--Qwen3.5-4B-LookAtMyQuant-1.2GB/snapshots/abc123")
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)

        let config: [String: Any] = ["model_type": "qwen3_5"]
        try JSONSerialization.data(withJSONObject: config).write(to: snapshot.appendingPathComponent("config.json"))
        try Data().write(to: snapshot.appendingPathComponent("artifact.json"))
        try Data(count: 1024).write(to: snapshot.appendingPathComponent("weights.bin"))
        let refsDir = hub.appendingPathComponent("models--shinmegamiboson--Qwen3.5-4B-LookAtMyQuant-1.2GB/refs")
        try fm.createDirectory(at: refsDir, withIntermediateDirectories: true)
        try "abc123".write(to: refsDir.appendingPathComponent("main"), atomically: true, encoding: .utf8)

        let service = ModelDiscoveryService(fileManager: fm)
        let models = await service.discoverModels(customCachePath: hub.path)

        XCTAssertEqual(models.count, 1)
        XCTAssertEqual(models.first?.runtimeKind, .lookAtMyQuant)
        XCTAssertEqual(models.first?.sizeBytes, 1024)
        XCTAssertEqual(models.first?.modality, .text)
    }

    func testIgnoresNonMLXRepoWithoutIndicators() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let hub = temp.appendingPathComponent("hub")
        let snapshot = hub.appendingPathComponent("models--someone--plain-model/snapshots/abc123")
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)

        let config: [String: Any] = ["model_type": "bert"]
        let configData = try JSONSerialization.data(withJSONObject: config)
        try configData.write(to: snapshot.appendingPathComponent("config.json"))
        try Data().write(to: snapshot.appendingPathComponent("model.safetensors"))

        let service = ModelDiscoveryService(fileManager: fm)
        let models = await service.discoverModels(customCachePath: hub.path)
        XCTAssertTrue(models.isEmpty)
    }
}
