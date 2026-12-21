import SwiftUI

struct GatewaySection: View {
    let appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Server")
                .font(.headline)
                .textCase(.uppercase)
                .foregroundStyle(.secondary)

            VStack(spacing: 8) {
                Text("Host")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextField("Host", text: Binding(
                    get: { appState.configuration.host },
                    set: { appState.configuration.host = $0 }
                ))
                .textFieldStyle(.roundedBorder)

                Text("Port")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextField("Port", value: Binding(
                    get: { appState.configuration.port },
                    set: { appState.configuration.port = $0 }
                ), formatter: NumberFormatter())
                .textFieldStyle(.roundedBorder)
            }

            Text("Every runtime is served at this address and switched automatically. Each model server runs on an internal loopback port.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}
