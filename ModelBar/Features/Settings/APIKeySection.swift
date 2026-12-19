import AppKit
import SwiftUI

struct APIKeySection: View {
    let appState: AppState

    @State private var freshlyGeneratedKey: String?
    @State private var confirmingRegenerate = false

    private var kind: ServerKind { appState.configuration.serverKind }

    private var apiKey: String? {
        appState.configuration.profiles[kind]?.apiKey
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("API Key")
                .font(.headline)
                .textCase(.uppercase)
                .foregroundStyle(.secondary)

            if let freshlyGeneratedKey {
                HStack(spacing: 8) {
                    TextField("API Key", text: .constant(freshlyGeneratedKey))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .labelsHidden()

                    Button("Copy") {
                        copy(freshlyGeneratedKey)
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Done") {
                        self.freshlyGeneratedKey = nil
                    }
                    .buttonStyle(.bordered)
                }

                Text("Copy it now - once you're done it will only show the last 5 characters.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if let apiKey {
                HStack(spacing: 8) {
                    Text(masked(apiKey))
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button("Copy") {
                        copy(apiKey)
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Regenerate") {
                        confirmingRegenerate = true
                    }
                    .buttonStyle(.bordered)

                    Button("Remove", role: .destructive) {
                        setKey(nil)
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                Button("Generate API Key") {
                    generate()
                }
                .buttonStyle(.borderedProminent)
            }

            Text(caption)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .confirmationDialog(
            "Regenerate API key?",
            isPresented: $confirmingRegenerate,
            titleVisibility: .visible
        ) {
            Button("Regenerate", role: .destructive) {
                generate()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The current key stops working and any connected clients must be updated.")
        }
    }

    private var caption: String {
        if kind.supportsAPIKey {
            "Clients must send Authorization: Bearer <key>. Changes apply after the server restarts."
        } else {
            "\(kind.displayName) doesn't support API keys yet, so the server won't enforce it - you can still use it in client configuration."
        }
    }

    private func generate() {
        let key = APIKeyGenerator.generate()
        setKey(key)
        freshlyGeneratedKey = key
    }

    private func setKey(_ key: String?) {
        appState.configuration.updateProfile(for: kind) { $0.apiKey = key }
    }

    private func copy(_ key: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(key, forType: .string)
    }

    private func masked(_ key: String) -> String {
        let visibleCount = min(5, key.count)
        let hiddenCount = key.count - visibleCount
        return String(repeating: "•", count: hiddenCount) + key.suffix(visibleCount)
    }
}
