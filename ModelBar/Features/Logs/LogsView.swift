import SwiftUI
import AppKit

struct LogsView: View {
    @Bindable var appState: AppState
    @State private var searchQuery = ""
    @State private var autoScroll = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Server Logs")
                        .font(.title2.weight(.semibold))
                    Text("Recent output from the managed MLX server process.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 8) {
                    Toggle("Auto-scroll", isOn: $autoScroll)
                        .toggleStyle(.button)
                        .font(.caption)

                    Button("Clear") {
                        appState.clearLogs()
                    }
                    .buttonStyle(.bordered)

                    Button("Copy") {
                        let filteredLogs = filteredLogsList.joined(separator: "\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(filteredLogs, forType: .string)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            HStack {
                TextField("Search logs...", text: $searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .frame(maxWidth: 200)

                if !searchQuery.isEmpty {
                    Button("Clear") {
                        searchQuery = ""
                    }
                    .font(.caption)
                    .buttonStyle(.plain)
                }
            }

            if !searchQuery.isEmpty {
                Text("Showing \(filteredLogsList.count) of \(appState.logs.count) lines")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            GroupBox {
                ScrollView {
                    ScrollViewReader { proxy in
                        LazyVStack(alignment: .leading, spacing: 2) {
                            if appState.logs.isEmpty {
                                Text("No logs yet.")
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                ForEach(Array(filteredLogsList.enumerated()), id: \.offset) { index, line in
                                    Text(line)
                                        .id(index)
                                        .font(.system(.caption, design: .monospaced))
                                        .textSelection(.enabled)
                                        .lineSpacing(2)
                                }
                            }
                        }
                        .padding(8)
                        .onChange(of: appState.logs.count) {
                            if autoScroll, !appState.logs.isEmpty {
                                proxy.scrollTo(appState.logs.count - 1, anchor: .bottom)
                            }
                        }
                        .onAppear {
                            if !appState.logs.isEmpty {
                                proxy.scrollTo(appState.logs.count - 1, anchor: .bottom)
                            }
                        }
                    }
                }
                .frame(minHeight: 360)
            }
        }
        .padding(20)
        .frame(minWidth: AppDimensions.logsWidth, minHeight: AppDimensions.logsHeight)
    }

    private var filteredLogsList: [String] {
        guard !searchQuery.isEmpty else {
            return appState.logs
        }
        return appState.logs.filter { $0.lowercased().contains(searchQuery.lowercased()) }
    }
}
