import XCTest
@testable import ModelBar

final class VersionComparatorTests: XCTestCase {
    func testDetectsNewerPatchVersion() {
        XCTAssertTrue(VersionComparator.isNewer("0.32.3", than: "0.32.2"))
        XCTAssertFalse(VersionComparator.isNewer("0.32.2", than: "0.32.2"))
    }

    func testDetectsNewerMinorAndMajor() {
        XCTAssertTrue(VersionComparator.isNewer("0.33.0", than: "0.32.9"))
        XCTAssertTrue(VersionComparator.isNewer("1.0.0", than: "0.99.99"))
        XCTAssertFalse(VersionComparator.isNewer("0.31.0", than: "0.32.0"))
    }

    func testIgnoresPrefixesAndTrailingComponents() {
        XCTAssertTrue(VersionComparator.isNewer("v0.2.30", than: "Strata 0.2.29"))
        XCTAssertFalse(VersionComparator.isNewer("v0.2.29", than: "0.2.29"))
        XCTAssertFalse(VersionComparator.isNewer("0.2", than: "0.2.0"))
    }

    func testHandlesMissingVersions() {
        XCTAssertFalse(VersionComparator.isNewer("", than: "1.0.0"))
        XCTAssertFalse(VersionComparator.isNewer("1.0.0", than: ""))
    }
}
