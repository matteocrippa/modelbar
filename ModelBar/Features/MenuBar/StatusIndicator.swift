import SwiftUI

struct StatusIndicator: View {
    let state: ServerState
    @State private var pulse: CGFloat = 1.0

    private var color: Color {
        switch state.statusColorName {
        case "green": return .green
        case "orange": return .orange
        case "red": return .red
        default: return .secondary
        }
    }

    private var icon: some View {
        Group {
            switch state {
            case .running:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .starting, .stopping:
                Image(systemName: "arrow.clockwise")
                    .foregroundStyle(.orange)
                    .rotationEffect(.degrees(pulse * 360))
                    .animation(.linear(duration: 1).repeatForever(autoreverses: false), value: pulse)
            case .error:
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.red)
            case .stopped:
                Image(systemName: "stop.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 16, height: 16)
    }

    var body: some View {
        icon
            .accessibilityLabel(state.displayName)
            .onAppear {
                withAnimation {
                    pulse = 2.0
                }
            }
    }
}
