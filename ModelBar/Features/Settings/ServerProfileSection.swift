import SwiftUI

struct ServerProfileSection: View {
    let appState: AppState
    let kind: ServerKind

    private var profile: ServerProfile {
        appState.configuration.profiles[kind] ?? .default(for: kind)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Server Profile")
                .font(.headline)
                .textCase(.uppercase)
                .foregroundStyle(.secondary)

            VStack(spacing: 8) {
                Text("Host")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextField("Host", text: Binding(
                    get: { profile.host },
                    set: { newValue in appState.configuration.updateProfile(for: kind) { $0.host = newValue } }
                ))
                .textFieldStyle(.roundedBorder)

                Text("Port")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextField("Port", value: Binding(
                    get: { profile.port },
                    set: { newValue in appState.configuration.updateProfile(for: kind) { $0.port = newValue } }
                ), formatter: NumberFormatter())
                .textFieldStyle(.roundedBorder)

                Text("Additional Arguments")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextField(argumentPlaceholder, text: Binding(
                    get: { profile.additionalArguments.joined(separator: " ") },
                    set: { newValue in appState.configuration.updateProfile(for: kind) { $0.additionalArguments = splitArguments(newValue) } }
                ))
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .lineLimit(3)

                if kind == .strata {
                    HStack {
                        Text("Context")
                            .font(.caption)
                        Spacer()
                        Picker("", selection: Binding(
                            get: { argumentValue("--context") ?? "default" },
                            set: { newValue in setArgument("--context", value: newValue == "default" ? nil : newValue) }
                        )) {
                            Text("Default").tag("default")
                            Text("32k").tag("32k")
                            Text("64k").tag("64k")
                            Text("128k").tag("128k")
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .frame(width: 120)
                    }
                    Text("How much text the model keeps in memory. Larger contexts need more GPU memory - on a 32 GB Mac 128k can run out while loading, 32k fits.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Divider()

                Text("Memory")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                HStack {
                    Text("Memory use")
                        .font(.caption)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { profile.effectiveMemoryMode },
                        set: { newValue in
                            appState.configuration.updateProfile(for: kind) { $0.memoryMode = newValue }
                        }
                    )) {
                        Text("Balanced").tag(MemoryMode.balanced)
                        Text("Max").tag(MemoryMode.max)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 180)
                }

                Text(memoryCaption)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if kind.isMLX {
                    Divider()

                    Text("Performance")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    if kind == .mlxLM {
                        HStack {
                            Text("Prompt cache size")
                                .font(.caption)
                            Spacer()
                            TextField("10", text: Binding(
                                get: { argumentValue("--prompt-cache-size") ?? "" },
                                set: { newValue in
                                    let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                    setArgument("--prompt-cache-size", value: trimmed.isEmpty ? nil : trimmed)
                                }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 80)
                        }
                    }

                    HStack {
                        Text("Draft model")
                            .font(.caption)
                        Spacer()
                        TextField("optional", text: Binding(
                            get: { argumentValue("--draft-model") ?? "" },
                            set: { newValue in
                                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                setArgument("--draft-model", value: trimmed.isEmpty ? nil : trimmed)
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                        .frame(width: 180)
                    }

                    Toggle("Trust remote code", isOn: Binding(
                        get: { profile.additionalArguments.contains("--trust-remote-code") },
                        set: { enabled in
                            setFlag("--trust-remote-code", enabled: enabled)
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.caption)

                    Text("A prompt cache reuses prefilled KV for repeated prompts. A smaller draft model enables speculative decoding for faster generation. Trust remote code allows repos with custom model code to load.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Divider()

                    HStack {
                        Text("KV cache precision")
                            .font(.caption)
                        Spacer()
                        Picker("", selection: Binding(
                            get: { kvPrecision },
                            set: { newValue in setArgument("--kv-bits", value: newValue.flagValue) }
                        )) {
                            Text("Full").tag(KVPrecision.full)
                            Text("8-bit").tag(KVPrecision.eight)
                            Text("4-bit").tag(KVPrecision.four)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 180)
                    }

                    HStack {
                        Text("Prefill step size")
                            .font(.caption)
                        Spacer()
                        TextField("2048", text: Binding(
                            get: { argumentValue("--prefill-step-size") ?? "" },
                            set: { newValue in
                                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                setArgument("--prefill-step-size", value: trimmed.isEmpty ? nil : trimmed)
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                    }

                    Text("Lower KV precision trades a little accuracy for much less GPU memory on long contexts. A smaller prefill step smooths memory spikes on long prompts.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var argumentPlaceholder: String {
        switch kind {
        case .mlxLM: "e.g. --prompt-cache-size 10"
        case .mlxVLM: "e.g. --max-kv-size 8192"
        case .lookAtMyQuant: "e.g. --reasoning-effort medium"
        case .strata: "e.g. --context 32k --parallel 2"
        }
    }

    private var memoryCaption: String {
        if kind == .strata {
            return "Balanced asks Strata to keep 25% of memory free for other apps. Max lets the engine use what it can."
        }
        let workingSet = MemoryBudget.workingSetBytes
        let budget = MemoryBudget.budgetBytes(for: profile.effectiveMemoryMode)
        let formatter = ByteCountFormatter()
        return "\(formatter.string(fromByteCount: budget)) of \(formatter.string(fromByteCount: workingSet)) GPU working set for the server · \(formatter.string(fromByteCount: workingSet - budget)) left for other apps"
    }

    private enum KVPrecision: Hashable {
        case full, eight, four

        var flagValue: String? {
            switch self {
            case .full: nil
            case .eight: "8"
            case .four: "4"
            }
        }
    }

    private var kvPrecision: KVPrecision {
        switch argumentValue("--kv-bits") {
        case "8": .eight
        case "4": .four
        default: .full
        }
    }

    private func argumentValue(_ flag: String) -> String? {
        let args = profile.additionalArguments
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    private func setArgument(_ flag: String, value: String?) {
        appState.configuration.updateProfile(for: kind) { profile in
            var args = profile.additionalArguments
            if let index = args.firstIndex(of: flag) {
                args.remove(at: index)
                if index < args.count, !args[index].hasPrefix("-") {
                    args.remove(at: index)
                }
            }
            if let value {
                args += [flag, value]
            }
            profile.additionalArguments = args
        }
    }

    private func setFlag(_ flag: String, enabled: Bool) {
        appState.configuration.updateProfile(for: kind) { profile in
            var args = profile.additionalArguments
            args.removeAll { $0 == flag }
            if enabled {
                args.append(flag)
            }
            profile.additionalArguments = args
        }
    }

    private func splitArguments(_ value: String) -> [String] {
        value.split(whereSeparator: \.isWhitespace).map(String.init)
    }
}
