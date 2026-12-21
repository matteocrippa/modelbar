import SwiftUI
import AppKit

struct MenuBarView: View {
    @Bindable var appState: AppState
    @Environment(\.openWindow) private var openWindow
    @State private var showQuickActions = false
    @State private var showErrorDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header with status
            HStack {
                Text(appState.configuration.serverKind.displayName)
                    .font(.system(size: 13, weight: .semibold))

                Spacer()

                StatusIndicator(state: appState.serverState)
            }

            // Model selector
            if appState.isLoadingModels {
                HStack {
                    ProgressView()
                        .scaleEffect(0.8)
                    Text("Loading models...")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                Menu {
                    ForEach(appState.models) { model in
                        Button(model.name) {
                            Task { await appState.selectModel(model) }
                        }
                        .disabled(appState.selectedModel?.id == model.id)
                    }
                } label: {
                    Text(appState.selectedModel?.name ?? "Select model")
                        .font(.system(size: 13, weight: .medium))
                }
                .menuStyle(.borderlessButton)

                if let subtitle = appState.selectedModel?.displaySubtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            // Server info
            if appState.serverState.isActive {
                HStack {
                    Text("Host")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(appState.configuration.host)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.primary)
                }

                HStack {
                    Text("Port")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(appState.configuration.port))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.primary)
                }

                HStack {
                    Text("PID")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(appState.pid.map(String.init) ?? "—")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.primary)
                }
            } else if let error = appState.lastError, !error.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.caption)
                        Text("Error")
                            .font(.caption)
                            .foregroundStyle(.red)
                        Spacer()
                        Button("Retry") {
                            Task { await appState.startServer() }
                        }
                        .font(.caption)
                        .buttonStyle(.plain)
                    }
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    if error.localizedCaseInsensitiveContains("memory") || error.localizedCaseInsensitiveContains("does not fit") {
                        Text(memoryTip)
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                            .lineLimit(3)
                    }
                }
            }

            // Start/Stop button
            if appState.serverState == .running || appState.serverState == .starting {
                HStack(spacing: 8) {
                    Button("Stop Server") {
                        Task { await appState.stopServer() }
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut("s", modifiers: [.command, .shift])

                    Button("Restart") {
                        Task { await appState.restartServer() }
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut("r", modifiers: [.command])
                    .disabled(appState.serverState == .starting)
                }
            } else {
                Button("Start Server") {
                    Task { await appState.startServer() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canStartServer)
                .keyboardShortcut("s", modifiers: [.command])

                if let message = startBlockerMessage {
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if appState.selectedModel?.source == .manual, appState.selectedModel?.localPath == nil {
                    Text("Starting will download this model from Hugging Face first.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            // Action buttons
            HStack(spacing: 8) {
                Button {
                    bringWindowToFront(id: "settings", title: "ModelBar Settings")
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .buttonStyle(.plain)
                .keyboardShortcut(",", modifiers: [.command])

                Button {
                    bringWindowToFront(id: "logs", title: "ModelBar Logs")
                } label: {
                    Label("Logs", systemImage: "doc.text")
                }
                .buttonStyle(.plain)
                .keyboardShortcut("l", modifiers: [.command])

                Spacer()

                Button {
                    NSApp.terminate(nil)
                } label: {
                    Label("Quit", systemImage: "power")
                }
                .buttonStyle(.plain)
                .keyboardShortcut("q", modifiers: [.command])
            }
        }
        .padding(16)
        .frame(width: AppDimensions.menuBarWidth)
    }

    private var memoryTip: String {
        if appState.configuration.serverKind == .strata {
            return "Tip: lower the context in Settings › Advanced (32k fits a 32 GB Mac), or close apps that use GPU memory."
        }
        return "Tip: free RAM by closing apps, or raise the Metal limit: sudo sysctl iogpu.wired_limit_mb=<MB>"
    }

    private var canStartServer: Bool {
        appState.selectedModel != nil
            && appState.serverState != .stopping
            && appState.runtime.isValid(for: appState.configuration.serverKind)
    }

    private var startBlockerMessage: String? {
        guard !appState.serverState.isActive else { return nil }
        if appState.selectedModel == nil {
            return "Select a model to start."
        }
        if !appState.runtime.isValid(for: appState.configuration.serverKind) {
            let kind = appState.configuration.serverKind
            let location = kind.isMLX ? " in the selected Python environment" : ""
            return "\(kind.displayName) is not installed\(location)."
        }
        return nil
    }

    /// Opens the window if needed and brings it above every other window and
    /// app, since accessory apps do not get normal activation ordering.
    private func bringWindowToFront(id: String, title: String) {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: id)
        DispatchQueue.main.async {
            guard let window = NSApp.windows.first(where: { $0.title == title }) else { return }
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
    }
}
