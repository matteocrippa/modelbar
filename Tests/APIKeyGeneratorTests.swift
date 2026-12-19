import XCTest
@testable import ModelBar

final class APIKeyGeneratorTests: XCTestCase {
    func testGenerateHasPrefix() {
        XCTAssertTrue(APIKeyGenerator.generate().hasPrefix(APIKeyGenerator.prefix))
    }

    func testGenerateUsesURLSafeCharacters() {
        let key = APIKeyGenerator.generate()
        let body = key.dropFirst(APIKeyGenerator.prefix.count)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        XCTAssertFalse(body.isEmpty)
        XCTAssertTrue(body.unicodeScalars.allSatisfy { allowed.contains($0) })
    }

    func testGenerateIsUnique() {
        let keys = Set((0..<100).map { _ in APIKeyGenerator.generate() })
        XCTAssertEqual(keys.count, 100)
    }
}
