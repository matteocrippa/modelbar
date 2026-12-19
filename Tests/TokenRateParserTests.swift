import XCTest
@testable import ModelBar

final class TokenRateParserTests: XCTestCase {
    func testParsesMLXGenerationRate() {
        let line = "Prompt: 128 tokens, 512.0 tokens-per-sec\nGeneration: 64 tokens, 42.5 tokens-per-sec"
        XCTAssertEqual(TokenRateParser.parse(line: line), 42.5)
    }

    func testParsesLlamaCppStyleRate() {
        let line = "n_decode(64)  tg128: 31.25 t/s"
        XCTAssertEqual(TokenRateParser.parse(line: line), 31.25)
    }

    func testIgnoresPromptProcessingRate() {
        XCTAssertNil(TokenRateParser.parse(line: "Prompt: 512 tokens, 900.0 tokens-per-sec"))
        XCTAssertNil(TokenRateParser.parse(line: "pp512: 1200.4 t/s"))
    }

    func testPrefersGenerationWhenBothAppearOnSameLine() {
        let line = "prefill 200 t/s, decode generation 25.0 tok/s"
        XCTAssertEqual(TokenRateParser.parse(line: line), 25.0)
    }

    func testReturnsNilWithoutRate() {
        XCTAssertNil(TokenRateParser.parse(line: "Loading model weights..."))
        XCTAssertNil(TokenRateParser.parse(line: "Server is ready at http://127.0.0.1:8080"))
    }

    func testParsesIntegerRate() {
        XCTAssertEqual(TokenRateParser.parse(line: "generation: 87 tokens/s"), 87)
    }
}
