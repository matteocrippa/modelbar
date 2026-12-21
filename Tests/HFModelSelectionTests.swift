import XCTest
@testable import ModelBar

final class HFModelSelectionTests: XCTestCase {
    private func file(_ path: String, _ size: Int64) -> HFModelResult.WeightFile {
        HFModelResult.WeightFile(path: path, size: size)
    }

    func testKeepsAllShardsOfAShardedModelTogether() {
        let variants = HFModelResult.makeVariants(from: [
            file("model-00002-of-00003.safetensors", 100),
            file("model-00001-of-00003.safetensors", 100),
            file("model-00003-of-00003.safetensors", 100),
        ])
        XCTAssertEqual(variants.count, 1)
        XCTAssertEqual(variants.first?.files.count, 3)
        XCTAssertEqual(variants.first?.sizeBytes, 300)
    }

    func testExposesEveryAlternativeVariantWithBestFirst() {
        let variants = HFModelResult.makeVariants(from: [
            file("Qwen4-35B-A3B-Balanced-v3.strata", 24_869_666_816),
            file("Qwen4-35B-A3B-Balanced.strata", 22_636_199_936),
            file("Qwen4-35B-A3B-MTP.strata", 375_226_368),
            file("Qwen4-35B-A3B-Vision.strata", 900),
        ])
        XCTAssertEqual(variants.count, 4)
        XCTAssertEqual(variants.first?.displayName, "Qwen4-35B-A3B-Balanced.strata")
        // Experimental variants rank last, smallest first on ties.
        XCTAssertEqual(variants.suffix(2).map(\.displayName), ["Qwen4-35B-A3B-Vision.strata", "Qwen4-35B-A3B-MTP.strata"])
    }

    func testPenalizesExperimentalVariants() {
        let variants = HFModelResult.makeVariants(from: [
            file("Model-MTP.strata", 10),
            file("Model-Plain.strata", 20),
        ])
        XCTAssertEqual(variants.first?.displayName, "Model-Plain.strata")
    }

    func testEmptyInputReturnsNoVariants() {
        XCTAssertTrue(HFModelResult.makeVariants(from: []).isEmpty)
    }

    func testPackedRepoKeepsEveryPackedFileInOneVariant() {
        let variants = HFModelResult.makeVariants(from: [
            file("layer_00_packed.safetensors", 100),
            file("layer_01_packed.safetensors", 200),
            file("embed_packed.safetensors", 50),
        ], packed: true)
        XCTAssertEqual(variants.count, 1)
        XCTAssertEqual(variants.first?.files.count, 3)
        XCTAssertEqual(variants.first?.sizeBytes, 350)
    }

    func testDetectsPackedLookAtMyQuantRepos() {
        XCTAssertTrue(HFModelResult.isPackedRepo(
            repoID: "shinmegamiboson/Qwen4-35B-A3B-LookAtMyQuant-14.0GB",
            tags: [],
            paths: ["config.json"]
        ))
        XCTAssertTrue(HFModelResult.isPackedRepo(
            repoID: "someone/model",
            tags: ["lookatmyquant"],
            paths: []
        ))
        XCTAssertTrue(HFModelResult.isPackedRepo(
            repoID: "someone/model",
            tags: [],
            paths: ["artifact.json", "weights.bin"]
        ))
        XCTAssertTrue(HFModelResult.isPackedRepo(
            repoID: "someone/model",
            tags: [],
            paths: ["manifest.json", "spine.safetensors"]
        ))
        XCTAssertFalse(HFModelResult.isPackedRepo(
            repoID: "mlx-community/Qwen3-8B-4bit",
            tags: ["mlx"],
            paths: ["config.json", "model.safetensors"]
        ))
    }
}
