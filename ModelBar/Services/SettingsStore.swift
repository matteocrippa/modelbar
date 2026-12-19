import AppKit
import Foundation
import OSLog
import ServiceManagement

actor SettingsStore {
    static let shared = SettingsStore()

    private let logger = Logger(subsystem: "ai.modelbar", category: "SettingsStore")
    private let fileManager: FileManager
    private let configURL: URL

    init(fileManager: FileManager = .default, configURL: URL? = nil) {
        self.fileManager = fileManager
        if let configURL {
            self.configURL = configURL
        } else {
            let home = fileManager.homeDirectoryForCurrentUser
            self.configURL = home.appendingPathComponent(".modelbar/config.json")
        }
    }

    func load() -> ServerConfiguration {
        do {
            let data = try Data(contentsOf: configURL)
            let decoder = JSONDecoder()
            var config = try decoder.decode(ServerConfiguration.self, from: data)
            var changed = false
            for kind in ServerKind.allCases {
                var profile = config.profiles[kind] ?? .default(for: kind)
                let (sanitized, removed) = ServerConfiguration.sanitizedAdditionalArguments(profile.additionalArguments, for: kind)
                if !removed.isEmpty {
                    logger.warning("Removing unsupported \(kind.displayName, privacy: .public) server arguments from config: \(removed.joined(separator: " "), privacy: .public)")
                    profile.additionalArguments = sanitized
                    config.profiles[kind] = profile
                    changed = true
                }
            }
            if changed {
                try? save(config)
            }
            logger.info("Loaded config from \(self.configURL.path, privacy: .public)")
            return config
        } catch {
            logger.info("Using default config: \(error.localizedDescription, privacy: .public)")
            return .default
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) async throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try await SMAppService.mainApp.unregister()
        }
    }

    func isLaunchAtLogin() -> Bool {
        SMAppService.mainApp.status == .enabled
    }

    func save(_ configuration: ServerConfiguration) throws {
        let directory = configURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(configuration)
        try data.write(to: configURL, options: .atomic)
        // The file can hold an API key, so keep it owner-readable only.
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        logger.info("Saved config to \(self.configURL.path, privacy: .public)")
    }
}
