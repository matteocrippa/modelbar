import Foundation
import OSLog

actor RuntimeUpdateService {
    private let logger = Logger(subsystem: "ai.modelbar", category: "RuntimeUpdate")
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// Latest published version of the runtime for a server kind, or nil
    /// when it cannot be determined (e.g. offline).
    func latestVersion(for kind: ServerKind) async -> String? {
        switch kind {
        case .mlxLM:
            return await pypiVersion(package: "mlx-lm")
        case .mlxVLM:
            return await pypiVersion(package: "mlx-vlm")
        case .lookAtMyQuant:
            return await pypiVersion(package: "lookatmyquant")
        case .strata:
            return await gitHubLatestReleaseVersion(repository: "Niko1221/Strata")
        }
    }

    private func pypiVersion(package: String) async -> String? {
        guard let url = URL(string: "https://pypi.org/pypi/\(package)/json") else { return nil }
        guard let json = await fetchJSON(url) as? [String: Any],
              let info = json["info"] as? [String: Any] else {
            return nil
        }
        return info["version"] as? String
    }

    private func gitHubLatestReleaseVersion(repository: String) async -> String? {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else { return nil }
        guard let json = await fetchJSON(url) as? [String: Any] else { return nil }
        return json["tag_name"] as? String
    }

    private func fetchJSON(_ url: URL) async -> Any? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            logger.debug("Version lookup failed for \(url.absoluteString, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
