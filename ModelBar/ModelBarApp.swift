import SwiftUI
import AppKit

@main
struct ModelBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(appState: appState)
                .task {
                    appDelegate.appState = appState
                    await appState.bootstrapIfNeeded()
                }
        } label: {
            HStack(spacing: 4) {
                Image("ServerOff")
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: appState.serverState == .running ? 18 : 16,
                           height: appState.serverState == .running ? 18 : 16)
                if appState.serverState == .running {
                    Image(systemName: "play.fill")
                        .font(.system(size: 6, weight: .bold))
                    if let rate = appState.tokensPerSecond {
                        Text(rate, format: .number.precision(.fractionLength(0...1)))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                        Text("tok/s")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .menuBarExtraStyle(.window)

        Window("ModelBar Settings", id: "settings") {
            SettingsView(appState: appState)
        }
        .defaultSize(width: 600, height: 500)

        Window("ModelBar Logs", id: "logs") {
            LogsView(appState: appState)
        }
        .defaultSize(width: 760, height: 520)
    }
}
