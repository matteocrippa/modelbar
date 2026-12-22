import SwiftUI

struct SettingsView: View {
    @Bindable var appState: AppState
    @State private var showAdvanced = false
    @State private var persistedConfiguration: ServerConfiguration?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                RuntimeSection(appState: appState)
                Divider()
                ModelSection(appState: appState)
                Divider()
                RunSection(appState: appState)
                Divider()
                advancedSection
            }
            .padding(20)
        }
        .frame(width: AppDimensions.settingsWidth, height: AppDimensions.settingsHeight)
        .task {
            await appState.bootstrapIfNeeded()
            persistedConfiguration = appState.configuration
            await appState.checkForRuntimeUpdates()
        }
        .task(id: appState.configuration) {
            await persistConfigurationWhenIdle()
        }
    }

    private var advancedSection: some View {
        DisclosureGroup(isExpanded: $showAdvanced) {
            VStack(alignment: .leading, spacing: 16) {
                GatewaySection(appState: appState)
                Divider()
                APIKeySection(appState: appState)
                Divider()
                ServerProfileSection(appState: appState, kind: appState.configuration.serverKind)
                Divider()
                RuntimeAdvancedSection(appState: appState)
                Divider()
                ModelCacheSection(appState: appState)
                Divider()
                Toggle("Stop server on quit", isOn: $appState.configuration.stopServerOnQuit)
            }
            .padding(.top, 12)
        } label: {
            Label("Advanced", systemImage: "slider.horizontal.3")
                .font(.headline)
        }
    }

    /// Debounced auto-save: every edit restarts a short timer, and only the
    /// final configuration is written once the user pauses.
    private func persistConfigurationWhenIdle() async {
        guard let persisted = persistedConfiguration else {
            persistedConfiguration = appState.configuration
            return
        }
        guard persisted != appState.configuration else { return }
        do {
            try await Task.sleep(for: .milliseconds(600))
        } catch {
            return
        }
        let updated = appState.configuration
        persistedConfiguration = updated
        await appState.saveConfiguration()
        for kind in ServerKind.allCases where persisted.runtimePath(for: kind) != updated.runtimePath(for: kind) {
            await appState.refreshRuntime(for: kind)
        }
    }
}

#Preview {
    SettingsView(appState: AppState())
}
