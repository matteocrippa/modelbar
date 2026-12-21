import AppKit
import SwiftUI

struct RuntimeSection: View {
    let appState: AppState

    private var kind: ServerKind { appState.configuration.serverKind }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StepHeader(number: 1, title: "Runtime")

            HStack(spacing: 8) {
                Image(systemName: appState.runtime.isValid(for: kind) ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(appState.runtime.isValid(for: kind) ? .green : .orange)
                Text(appState.runtime.statusMessage(for: kind))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                if !appState.runtime.isValid(for: kind) {
                    Button {
                        Task { await appState.installRuntime() }
                    } label: {
                        if appState.isInstallingRuntime {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Installing…")
                            }
                        } else {
                            Text(installButtonTitle)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(appState.isInstallingRuntime)
                } else if appState.runtimeUpdateAvailable, let latest = appState.latestRuntimeVersion {
                    Button {
                        Task { await appState.updateRuntime() }
                    } label: {
                        if appState.isUpdatingRuntime {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Updating…")
                            }
                        } else {
                            Text("Update to \(latest)")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(appState.isUpdatingRuntime)
                } else if appState.isCheckingForUpdates {
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
        .task(id: appState.configuration.serverKind) {
            await appState.checkForRuntimeUpdates()
        }
    }

    private var installButtonTitle: String {
        switch kind {
        case .mlxLM, .mlxVLM: "Install MLX"
        case .lookAtMyQuant: "Install LookAtMyQuant"
        case .strata: "Install Strata"
        }
    }
}

struct RuntimeAdvancedSection: View {
    let appState: AppState

    private var kind: ServerKind { appState.configuration.serverKind }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Runtime")
                .font(.headline)
                .textCase(.uppercase)
                .foregroundStyle(.secondary)

            Text(runtimePathLabel)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack {
                TextField("Path (optional)", text: Binding(
                    get: { appState.configuration.pythonEnvironmentPath ?? "" },
                    set: { appState.configuration.pythonEnvironmentPath = $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                ))
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                Button("Browse…") {
                    selectPythonPath()
                }
            }

            Toggle("Launch at login", isOn: Binding(
                get: { appState.launchAtLogin },
                set: { newValue in Task { await appState.setLaunchAtLogin(newValue) } }
            ))
            .font(.subheadline)
        }
    }

    private var runtimePathLabel: String {
        switch kind {
        case .mlxLM, .mlxVLM: "Python Environment Path"
        case .lookAtMyQuant: "LookAtMyQuant Runtime Path"
        case .strata: "Strata Runtime Path"
        }
    }

    private func selectPythonPath() {
        let panel = NSOpenPanel()
        panel.title = "Select \(runtimeName) Environment"
        panel.message = runtimePathPrompt
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowedContentTypes = []
        panel.directoryURL = appState.configuration.pythonEnvironmentPath.flatMap { URL(fileURLWithPath: $0) } ?? appState.runtime.environmentPath
            ?? URL(fileURLWithPath: NSHomeDirectory())

        guard panel.runModal() == .OK, let url = panel.url else { return }
        appState.configuration.pythonEnvironmentPath = url.path
        Task { await appState.refreshRuntime() }
    }

    private var runtimeName: String {
        switch kind {
        case .mlxLM, .mlxVLM: "Python"
        case .lookAtMyQuant: "LookAtMyQuant"
        case .strata: "Strata"
        }
    }

    private var runtimePathPrompt: String {
        switch kind {
        case .mlxLM, .mlxVLM: "Choose a Python environment containing bin/mlx_lm.server or bin/mlx_vlm.server"
        case .lookAtMyQuant: "Choose a directory containing bin/lamq"
        case .strata: "Choose a directory containing the strata executable"
        }
    }
}

struct StepHeader: View {
    let number: Int
    let title: String

    var body: some View {
        HStack(spacing: 8) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.accentColor.opacity(0.2)))
            Text(title)
                .font(.headline)
        }
    }
}
