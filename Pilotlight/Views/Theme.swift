import SwiftUI

// Flat on purpose: system surfaces, no gradients or glows. The product
// pictures, the type and the data are the design.

extension View {
    /// The surface everything sits on. `tint` outlines it when something's wrong.
    func card(cornerRadius: CGFloat = 12, tint: Color? = nil) -> some View {
        background(Color.cardSurface, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                if let tint { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(tint, lineWidth: 1.5) }
            }
    }

    func pageBackground() -> some View {
        background(Color.page.ignoresSafeArea())
    }
}

extension Color {
    #if os(macOS)
    static let page = Color(nsColor: .windowBackgroundColor)
    static let cardSurface = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.055) : NSColor(white: 0, alpha: 0.04)
    })
    #else
    static let page = Color(uiColor: .systemGroupedBackground)
    static let cardSurface = Color(uiColor: .secondarySystemGroupedBackground)
    #endif
}

/// A small fact with a coloured mark beside it.
struct Fact: View {
    let text: String
    let symbol: String
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(color)
                .font(symbol == "circle.fill" ? .system(size: 7) : .caption2)
            Text(text).lineLimit(1)
        }
        .font(.caption)
    }
}

extension TailscaleStatus {
    var color: Color {
        switch state {
        case .connected: warnings.isEmpty && !expiresSoon() ? .green : .orange
        case .offline, .needsLogin: .orange
        case .stopped, .notInstalled: .gray
        }
    }

    var symbol: String {
        switch state {
        case .connected: "checkmark.circle.fill"
        case .offline, .needsLogin: "exclamationmark.triangle.fill"
        case .stopped, .notInstalled: "minus.circle.fill"
        }
    }

    /// What to know beyond the address, if anything.
    var note: String? {
        if state == .needsLogin { return "Sign in to Tailscale on this machine" }
        if state == .offline { return "Running, but can't reach Tailscale" }
        if let keyExpiry, expiresSoon() { return keyExpiry < Date() ? "Sign-in has expired" : "Sign-in expires \(keyExpiry.formatted(.relative(presentation: .named)))" }
        return warnings.first ?? update.map { "Version \($0) available" }
    }
}
