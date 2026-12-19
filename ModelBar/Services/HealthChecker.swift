import Foundation
import OSLog

actor HealthChecker {
    private let logger = Logger(subsystem: "ai.modelbar", category: "HealthChecker")
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func waitUntilReady(baseURL: URL, apiKey: String? = nil, timeout: Duration = .seconds(120), pollInterval: Duration = .milliseconds(500)) async throws {
        let deadline = ContinuousClock.now + timeout

        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if await isReady(baseURL: baseURL, apiKey: apiKey) {
                return
            }
            try await Task.sleep(for: pollInterval)
        }

        throw HealthCheckError.timeout
    }

    func isReady(baseURL: URL, apiKey: String? = nil) async -> Bool {
        let modelsURL = baseURL.appendingPathComponent("v1/models")
        var request = URLRequest(url: modelsURL)
        request.timeoutInterval = 2
        request.httpMethod = "GET"
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            return (200...299).contains(http.statusCode)
        } catch {
            logger.debug("Health check failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    enum HealthCheckError: LocalizedError {
        case timeout

        var errorDescription: String? {
            switch self {
            case .timeout:
                "Server did not become ready before timeout"
            }
        }
    }
}
