import XCTest
@testable import ModelBar

final class MLXLaunchTests: XCTestCase {
    private let serverExecutable = URL(fileURLWithPath: "/runtime/bin/mlx_lm.server")
    private let pythonExecutable = URL(fileURLWithPath: "/runtime/bin/python3")
    private let baseArguments = ["--model", "mlx-community/Qwen3-8B-4bit", "--port", "8080"]

    func testMaxLaunchesTheServerDirectly() {
        let spec = MLXLaunch.resolve(
            executable: serverExecutable,
            arguments: baseArguments,
            moduleName: "mlx_lm.server",
            pythonPath: pythonExecutable,
            memoryMode: .max
        )

        XCTAssertEqual(spec.executable, serverExecutable)
        XCTAssertEqual(spec.arguments, baseArguments)
    }

    func testBalancedWrapsTheServerInTheMemoryShim() {
        let spec = MLXLaunch.resolve(
            executable: serverExecutable,
            arguments: baseArguments,
            moduleName: "mlx_lm.server",
            pythonPath: pythonExecutable,
            memoryMode: .balanced
        )

        XCTAssertEqual(spec.executable, pythonExecutable)
        XCTAssertEqual(Array(spec.arguments.prefix(3)), ["-c", MLXLaunch.memoryShim, "mlx_lm.server"])
        XCTAssertEqual(Array(spec.arguments.suffix(from: 3)), baseArguments)
    }

    func testBalancedFallsBackWithoutAPythonPath() {
        let spec = MLXLaunch.resolve(
            executable: serverExecutable,
            arguments: baseArguments,
            moduleName: "mlx_lm.server",
            pythonPath: nil,
            memoryMode: .balanced
        )

        XCTAssertEqual(spec.executable, serverExecutable)
        XCTAssertEqual(spec.arguments, baseArguments)
    }

    func testMemoryShimReadsTheBudgetFromTheEnvironment() {
        XCTAssertTrue(MLXLaunch.memoryShim.contains("MODELBAR_MEMORY_BUDGET_BYTES"))
        XCTAssertEqual(MLXLaunch.budgetEnvironmentKey, "MODELBAR_MEMORY_BUDGET_BYTES")
    }
}
