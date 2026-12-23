import SwiftUI

/// Validated for colour-blind separation on light and dark; each metric keeps
/// its colour everywhere, widgets included.
nonisolated enum ChartPalette {
    static let cpuUser = adaptive(0x257DE0, 0x338CED)
    static let cpuSystem = adaptive(0xF47230, 0xE76624)
    static let memApp = adaptive(0x00B894, 0x00A888)
    static let memWired = adaptive(0xF2A600, 0xD28E05)
    static let memCompressed = adaptive(0xEE7FAC, 0xE24D8B)
    static let netIn = adaptive(0xF47230, 0xE76624)
    static let netOut = adaptive(0x257DE0, 0x338CED)

    static let disk = adaptive(0x64748B, 0x8494AD)

    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        func rgb(_ hex: UInt32) -> (CGFloat, CGFloat, CGFloat) {
            (CGFloat(hex >> 16 & 0xFF) / 255, CGFloat(hex >> 8 & 0xFF) / 255, CGFloat(hex & 0xFF) / 255)
        }
        #if os(macOS)
        return Color(nsColor: NSColor(name: nil) { appearance in
            let (r, g, b) = rgb(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        })
        #else
        return Color(uiColor: UIColor { traits in
            let (r, g, b) = rgb(traits.userInterfaceStyle == .dark ? dark : light)
            return UIColor(red: r, green: g, blue: b, alpha: 1)
        })
        #endif
    }
}
