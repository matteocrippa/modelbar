import SwiftUI

struct ModelSection: View {
    let appState: AppState
    @State private var query = ""
    @State private var downloadingID: String?
    @State private var selectedVariants: [String: HFModelResult.Variant] = [:]
    @State private var modelToDelete: ModelDescriptor?

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var localModels: [ModelDescriptor] {
        guard !trimmedQuery.isEmpty else { return appState.models }
        return appState.models
            .filter { $0.name.localizedCaseInsensitiveContains(trimmedQuery) || $0.identifier.localizedCaseInsensitiveContains(trimmedQuery) }
    }

    private var localIdentifiers: Set<String> {
        Set(appState.models.map { $0.identifier.lowercased() })
    }

    private var remoteResults: [HFModelResult] {
        appState.hfSearchResults
            .filter { !localIdentifiers.contains($0.repoID.lowercased()) }
            .prefix(10)
            .map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StepHeader(number: 2, title: "Model")

            HStack {
                TextField("Search models", text: $query)
                    .textFieldStyle(.roundedBorder)
                if appState.isSearchingHF {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if let downloadingID, let progress = appState.downloadProgress {
                VStack(alignment: .leading, spacing: 4) {
                    if let fraction = progress.fractionCompleted {
                        ProgressView(value: fraction)
                        Text("\(downloadingID) · \(Int(fraction * 100))% · \(progress.message)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        ProgressView()
                        Text("\(downloadingID) · \(progress.message)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            if let error = appState.modelError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if localModels.isEmpty && remoteResults.isEmpty && !appState.isSearchingHF {
                Text(trimmedQuery.isEmpty ? "No models available for this server kind." : "No models match “\(trimmedQuery)”.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(localModels) { model in
                        localRow(model)
                    }
                    ForEach(remoteResults) { result in
                        remoteRow(result)
                    }
                }
            }
        }
        .task(id: "\(appState.configuration.serverKind.rawValue)|\(query)") {
            if !trimmedQuery.isEmpty {
                do {
                    try await Task.sleep(for: .milliseconds(350))
                } catch {
                    return
                }
            }
            await appState.searchHuggingFace(
                query: trimmedQuery,
                author: appState.configuration.serverKind.defaultHFAuthor
            )
        }
        .confirmationDialog(
            "Delete \(modelToDelete?.name ?? "model") from disk?",
            isPresented: Binding(
                get: { modelToDelete != nil },
                set: { if !$0 { modelToDelete = nil } }
            ),
            presenting: modelToDelete
        ) { model in
            Button("Delete", role: .destructive) {
                Task { await appState.removeCachedModel(model) }
                modelToDelete = nil
            }
        } message: { model in
            Text("\(model.identifier) will be removed from the Hugging Face cache and must be downloaded again before it can be used.")
        }
    }

    private func localRow(_ model: ModelDescriptor) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "internaldrive")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(model.displaySubtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Menu {
                if appState.selectedModel?.id != model.id {
                    Button("Use") {
                        Task { await appState.selectModel(model) }
                    }
                }
                if model.source == .discovered {
                    Button("Delete from disk", role: .destructive) {
                        modelToDelete = model
                    }
                }
                Button("Unregister (keep files)") {
                    Task { await appState.removeModel(model) }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            if appState.selectedModel?.id == model.id {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button("Use") {
                    Task { await appState.selectModel(model) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func remoteRow(_ result: HFModelResult) -> some View {
        let variant = selectedVariant(for: result)
        return HStack(spacing: 8) {
            Image(systemName: "cloud")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(result.displayName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if appState.modelFits(bytes: variant?.sizeBytes) {
                        Text("FITS")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(.green.opacity(0.25)))
                            .foregroundStyle(.green)
                    }
                }
                HStack(spacing: 8) {
                    if let size = result.sizeText(for: variant) {
                        Text(size)
                    }
                    Text("↓ \(result.downloads)")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if result.variants.count > 1 {
                Picker("", selection: Binding(
                    get: { variant },
                    set: { selectedVariants[result.repoID] = $0 }
                )) {
                    ForEach(result.variants) { option in
                        Text(option.displayName).tag(Optional(option))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(maxWidth: 180)
            }
            Button {
                download(result.repoID, variant: variant)
            } label: {
                if downloadingID == result.repoID {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Download")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(downloadingID != nil)
        }
    }

    private func selectedVariant(for result: HFModelResult) -> HFModelResult.Variant? {
        if let chosen = selectedVariants[result.repoID], result.variants.contains(chosen) {
            return chosen
        }
        return result.defaultVariant
    }

    private func download(_ identifier: String, variant: HFModelResult.Variant?) {
        downloadingID = identifier
        Task {
            appState.modelError = nil
            await appState.downloadModel(identifier: identifier, variantFiles: variant?.files.map(\.path) ?? [])
            downloadingID = nil
            await appState.refreshModels()
        }
    }
}
