import XCTest
@testable import ModelBar

final class MemoryBudgetTests: XCTestCase {
    func testMaxUsesFullWorkingSet() {
        XCTAssertEqual(MemoryBudget.budgetBytes(for: .max), MemoryBudget.workingSetBytes)
    }

    func testBalancedLeavesAQuarterFree() {
        let workingSet = MemoryBudget.workingSetBytes
        XCTAssertGreaterThan(workingSet, 0)
        XCTAssertEqual(MemoryBudget.budgetBytes(for: .balanced), Int64(Double(workingSet) * 0.75))
    }
}
