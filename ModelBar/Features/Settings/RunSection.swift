import SwiftUI

struct RunSection: View {
    let appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StepHeader(number: 3, title: "Run")

            HStack(spacing: 8) {
                StatusIndicator(state: appState.serverState)
                Text(appState.serverState.displayName)
                    .font(.subheadline)
                if let rate = appState.tokensPerSecond {
                    Text("· \(rate, format: .number.precision(.fractionLength(0...1))) tok/s")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if appState.serverState == .running || appState.serverState == .starting {
                    Button("Stop") {
                        Task { await appState.stopServer() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(appState.serverState == .starting)
                } else {
                    Button("Start") {
                        Task { await appState.startServer() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(appState.selectedModel == nil)
                }
            }

            HStack(spacing: 8) {
                Text(appState.selectedModel?.name ?? "No model selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if let endpoint = appState.endpoint {
                    Text(endpoint.absoluteString)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            if let error = appState.lastError, !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(3)
            }
        }
    }
}
