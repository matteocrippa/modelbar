import SwiftUI

struct ModelCacheSection: View {
    let appState: AppState
    @State private var modelToRemove: ModelDescriptor?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Model Cache")
                .font(.headline)
                .textCase(.uppercase)
                .foregroundStyle(.secondary)

            HStack {
                Button("Refresh Models") {
                    Task { await appState.refreshModels() }
                }
                .disabled(appState.isLoadingModels)
                if appState.isLoadingModels {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            TextField("Custom Cache Path (optional)", text: Binding(
                get: { appState.configuration.customModelCachePath ?? "" },
                set: { appState.configuration.customModelCachePath = $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            ))
            .textFieldStyle(.roundedBorder)
            .font(.system(.body, design: .monospaced))

            if appState.models.filter({ $0.source == .discovered }).isEmpty {
                Text("No local models found.")
                    .foregroundColor(.secondary)
            } else {
                ForEach(appState.models.filter({ $0.source == .discovered })) { model in
                    discoveredModelRow(model)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog(
            "Remove from cache?",
            isPresented: Binding(
                get: { modelToRemove != nil },
                set: { if !$0 { modelToRemove = nil } }
            ),
            presenting: modelToRemove
        ) { model in
            Button("Remove", role: .destructive) {
                Task { await appState.removeCachedModel(model) }
                modelToRemove = nil
            }
            Button("Unregister (keep files)") {
                Task { await appState.removeModel(model) }
                modelToRemove = nil
            }
        } message: { model in
            Text("This will delete \(model.name) from your Hugging Face cache. The model must be downloaded again before it can be used.")
        }
    }

    private func discoveredModelRow(_ model: ModelDescriptor) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(model.name)
                    .font(.headline)
                Text(model.identifier)
                    .font(.system(.body, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            Spacer()
            Menu {
                Button("Remove from cache", role: .destructive) {
                    self.modelToRemove = model
                }
                Button("Unregister (keep files)") {
                    Task { await appState.removeModel(model) }
                }
            } label: {
                Label("Options", systemImage: "ellipsis")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
    }
}
