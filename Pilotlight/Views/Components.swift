import SwiftUI

struct StatusDot: View {
    let status: Server.Status

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .overlay(Circle().strokeBorder(.black.opacity(0.15), lineWidth: 0.5))
            .accessibilityLabel(label)
    }

    var color: Color {
        switch status {
        case .online: .green
        case .stressed: .orange
        case .reconnecting: .gray
        case .away: .gray
        case .down: .red
        case .unanswered: .orange
        }
    }

    var label: String {
        switch status {
        case .online: "Online"
        case .stressed: "Under heavy load"
        case .reconnecting: "Connecting"
        case .away: "Asleep or away"
        case .down: "Down"
        case .unanswered: "On, but Pilotlight isn't answering"
        }
    }
}

struct AlertRow: View {
    let alert: AlertRecord

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(alert.title).font(.callout.weight(.medium))
                    Spacer()
                    Text(Format.time(alert.date)).font(.caption).foregroundStyle(.secondary)
                }
                Text(alert.body)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    private var icon: String {
        switch alert.kind {
        case .down: "bolt.horizontal.circle.fill"
        case .recovered: "checkmark.circle.fill"
        case .restart: "arrow.clockwise.circle"
        case .unexpectedRestart: "exclamationmark.triangle.fill"
        case .test: "bell.badge"
        case .containerStopped: "shippingbox.fill"
        case .containerRecovered: "shippingbox"
        case .internetDown: "wifi.exclamationmark"
        case .internetRestored: "globe"
        }
    }

    private var color: Color {
        switch alert.kind {
        case .down, .unexpectedRestart: .red
        case .containerStopped, .internetDown: .orange
        case .recovered, .containerRecovered, .internetRestored: .green
        case .restart, .test: .secondary
        }
    }
}
