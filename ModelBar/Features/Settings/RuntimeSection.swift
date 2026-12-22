import AppKit
import SwiftUI

struct RuntimeSection: View {
    let appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                StepHeader(number: 1, title: "Runtime")
                Spacer()
                if appState.isCheckingForUpdates {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button("Check for updates") {
                        Task { await appState.checkForRuntimeUpdates() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(ServerKind.allCases, id: \.self) { kind in
                    runtimeRow(kind)
                }
            }

            Text("Pick any model - the runtime that serves it is selected and started automatically.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func runtimeRow(_ kind: ServerKind) -> some View {
        let info = appState.runtimes[kind]
        let installed = info?.isValid(for: kind) ?? false
        return HStack(spacing: 8) {
            Image(systemName: installed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(installed ? .green : .orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(kind.displayName)
                    .font(.subheadline)
                Text(info?.statusMessage(for: kind) ?? "\(kind.displayName) not found")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if appState.installingKinds.contains(kind) {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Installing…")
                        .font(.caption)
                }
            } else if appState.updatingKinds.contains(kind) {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Updating…")
                        .font(.caption)
                }
            } else if !installed {
                Button(installButtonTitle(for: kind)) {
                    Task { await appState.installRuntime(for: kind) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(appState.installingKinds.contains(kind))
            } else if appState.runtimeUpdateAvailable(for: kind),
                      let latest = appState.latestRuntimeVersion(for: kind) {
                Button("Update to \(latest)") {
                    Task { await appState.updateRuntime(for: kind) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }

    private func installButtonTitle(for kind: ServerKind) -> String {
        switch kind {
        case .mlxLM, .mlxVLM: "Install MLX"
        case .lookAtMyQuant: "Install LookAtMyQuant"
        case .strata: "Install Strata"
        }
    }
}

struct RuntimeAdvancedSection: View {
    let appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Runtime Paths")
                .font(.headline)
                .textCase(.uppercase)
                .foregroundStyle(.secondary)

            ForEach(ServerKind.allCases, id: \.self) { kind in
                pathRow(kind)
            }

            Toggle("Launch at login", isOn: Binding(
                get: { appState.launchAtLogin },
                set: { newValue in Task { await appState.setLaunchAtLogin(newValue) } }
            ))
            .font(.subheadline)
        }
    }

    private func pathRow(_ kind: ServerKind) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(runtimePathLabel(for: kind))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                TextField("Path (optional)", text: Binding(
                    get: { appState.configuration.runtimePath(for: kind) ?? "" },
                    set: { newValue in
                        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        appState.configuration.updateProfile(for: kind) {
                            $0.runtimePath = trimmed.isEmpty ? nil : trimmed
                        }
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                Button("Browse…") {
                    selectPath(for: kind)
                }
            }
        }
    }

    private func runtimePathLabel(for kind: ServerKind) -> String {
        switch kind {
        case .mlxLM: "MLX LM Python Environment Path"
        case .mlxVLM: "MLX VLM Python Environment Path"
        case .lookAtMyQuant: "LookAtMyQuant Runtime Path"
        case .strata: "Strata Runtime Path"
        }
    }

    private func runtimePathPrompt(for kind: ServerKind) -> String {
        switch kind {
        case .mlxLM: "Choose a Python environment containing bin/mlx_lm.server"
        case .mlxVLM: "Choose a Python environment containing bin/mlx_vlm.server"
        case .lookAtMyQuant: "Choose a directory containing bin/lamq"
        case .strata: "Choose a directory containing the strata executable"
        }
    }

    private func selectPath(for kind: ServerKind) {
        let panel = NSOpenPanel()
        panel.title = "Select \(kind.displayName) Runtime"
        panel.message = runtimePathPrompt(for: kind)
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowedContentTypes = []
        panel.directoryURL = appState.configuration.runtimePath(for: kind)
            .flatMap { URL(fileURLWithPath: $0) }
            ?? appState.runtimes[kind]?.environmentPath
            ?? URL(fileURLWithPath: NSHomeDirectory())

        guard panel.runModal() == .OK, let url = panel.url else { return }
        appState.configuration.updateProfile(for: kind) { $0.runtimePath = url.path }
        Task { await appState.refreshRuntime(for: kind) }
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
