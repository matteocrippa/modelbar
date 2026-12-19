import Foundation

/// How an MLX server is launched. MLX has no CLI flag or environment variable
/// for a memory cap, so a Balanced budget is enforced by a tiny Python shim
/// that clamps every `mx.set_wired_limit` call before running the server module.
enum MLXLaunch {
    static let budgetEnvironmentKey = "MODELBAR_MEMORY_BUDGET_BYTES"

    static let memoryShim = """
    import importlib, os, sys
    import mlx.core as mx

    budget = int(os.environ.get("MODELBAR_MEMORY_BUDGET_BYTES", "0"))
    max_rec = int(mx.device_info().get("max_recommended_working_set_size") or 0)
    if budget > 0 and max_rec > 0:
        target = min(budget, max_rec)
        _original = mx.set_wired_limit

        def _clamped(limit, _original=_original, _target=target):
            wanted = int(limit) if limit else _target
            return _original(min(wanted, _target))

        mx.set_wired_limit = _clamped
        _original(target)

    module = importlib.import_module(sys.argv[1])
    sys.argv = [sys.argv[1]] + sys.argv[2:]
    module.main()
    """

    struct Spec: Equatable {
        var executable: URL
        var arguments: [String]
    }

    static func resolve(
        executable: URL,
        arguments: [String],
        moduleName: String,
        pythonPath: URL?,
        memoryMode: MemoryMode
    ) -> Spec {
        let direct = Spec(executable: executable, arguments: arguments)
        guard memoryMode == .balanced, let pythonPath else { return direct }
        return Spec(
            executable: pythonPath,
            arguments: ["-c", memoryShim, moduleName] + arguments
        )
    }
}
