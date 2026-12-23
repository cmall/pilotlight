import SwiftUI

/// Flat drawings for machines that don't come with a picture. No one's product
/// photos or logos: just enough to tell a Raspberry Pi from a server at a glance.
struct MachineDrawing: View {
    let kind: MachineKind
    let model: String
    let size: CGFloat

    private static let caseGray = Color(white: 0.36), dark = Color(white: 0.2), metal = Color(white: 0.76), light = Color(white: 0.55)
    private static let board = Color(red: 0.16, green: 0.5, blue: 0.3), lamp = Color(red: 0.35, green: 0.85, blue: 0.5)

    var body: some View {
        switch kind {
        case .virtual, .container, .tablet, .handheld:
            Image(systemName: symbol)
                .font(.system(size: size * 0.36, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: size * 0.78, height: size * 0.62)
                .background(Self.caseGray, in: RoundedRectangle(cornerRadius: size * 0.13))
        default:
            Canvas { context, _ in draw(context) }.frame(width: size, height: size)
        }
    }

    private var symbol: String {
        switch kind {
        case .virtual: "cube.transparent"
        case .container: "shippingbox"
        case .tablet: "rectangle.portrait"
        default: "gamecontroller"
        }
    }

    /// Everything below is in hundredths of the picture.
    private func draw(_ context: GraphicsContext) {
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat, _ color: Color) {
            let s = size / 100
            context.fill(Path(roundedRect: CGRect(x: x * s, y: y * s, width: w * s, height: h * s), cornerRadius: radius * s), with: .color(color))
        }
        switch kind {
        case .raspberryPi(.keyboard):
            box(6, 34, 88, 34, 6, Color(white: 0.88))
            for row in 0..<4 {
                for key in 0..<12 where row < 3 || key < 3 || key > 8 {
                    box(10.5 + CGFloat(key) * 6.7, 38.5 + CGFloat(row) * 6.6, 5.4, 5.3, 1, Color(white: 0.62))
                }
            }
            box(30.6, 58.3, 38.9, 5.3, 1, Color(white: 0.62))
        case .raspberryPi(.zero):
            box(10, 34, 80, 35, 6, Self.board)
            pins(box, x: 18, y: 37, count: 16)
            box(38, 48, 15, 15, 1.5, Self.dark)
            box(10, 47, 9, 11, 1, Self.metal)
            for x in [24.0, 60, 74] { box(x, 63, 10, 7, 1, Self.metal) }
        case .raspberryPi(.standard), .board:
            box(9, 24, 78, 54, 5, kind == .board ? Color(red: 0.17, green: 0.33, blue: 0.55) : Self.board)
            pins(box, x: 16, y: 27, count: 17)
            box(30, 42, 17, 17, 1.5, kind == .board ? Self.dark : Self.metal)
            box(52, 43, 10, 14, 1, Self.dark)
            // The network port moved to the other end on the Pi 4, and back on the 5.
            let networkFirst = model.contains("Pi 4")
            for (i, y) in [27.0, 44, 61].enumerated() {
                let isNetwork = i == (networkFirst ? 0 : 2)
                box(isNetwork ? 72 : 74, y, isNetwork ? 20 : 19, 13, 1, Self.metal)
                box(isNetwork ? 89 : 90, y + 2, isNetwork ? 3 : 3, 9, 0.5, Self.dark)
            }
            box(15, 72, 9, 7, 1, Self.metal)
            box(31, 72, 9, 7, 1, Self.metal)
            box(45, 72, 9, 7, 1, Self.metal)
        case .laptop:
            box(17, 25, 66, 43, 4, Self.dark)
            box(20, 28, 60, 37, 1.5, Color(red: 0.33, green: 0.52, blue: 0.75))
            box(8, 68, 84, 6, 3, Self.light)
            box(42, 68, 16, 2, 1, Self.caseGray)
        case .mini:
            box(15, 38, 70, 28, 6, Self.caseGray)
            box(20, 66, 60, 3, 1.5, Self.dark)
            box(23, 49, 10, 5, 1, Self.dark)
            box(37, 49, 10, 5, 1, Self.dark)
            box(51, 50, 6, 3, 1.5, Self.dark)
            box(72, 49, 5, 5, 2.5, Self.lamp)
        case .desktop:
            box(30, 14, 40, 72, 5, Self.caseGray)
            box(35, 20, 30, 5, 1.5, Self.dark)
            box(35, 28, 30, 5, 1.5, Self.dark)
            box(47, 39, 6, 6, 3, Self.lamp)
            for i in 0..<5 { box(37, 54 + CGFloat(i) * 5, 26, 2, 1, Self.dark) }
        case .nas:
            box(18, 24, 64, 54, 5, Self.caseGray)
            for i in 0..<4 {
                let x = 23 + CGFloat(i) * 13.8
                box(x, 30, 12, 36, 1.5, Self.dark)
                box(x + 4.5, 60, 3, 3, 1.5, Self.lamp)
            }
            box(23, 70, 14, 3, 1.5, Self.dark)
        default: // A server
            for i in 0..<3 {
                let y = 24 + CGFloat(i) * 18
                box(12, y, 76, 15, 3, Self.caseGray)
                for slot in 0..<4 { box(17 + CGFloat(slot) * 11, y + 4.5, 9, 6, 1, Self.dark) }
                box(72, y + 6, 3, 3, 1.5, Self.lamp)
                box(78, y + 6, 3, 3, 1.5, Self.light)
            }
        }
        if case .raspberryPi(let model) = kind {
            berry(context, x: model == .standard ? 60 : 80, y: model == .standard ? 70 : 68)
        }
    }

    /// A raspberry, the fruit: our own drawing, not Raspberry Pi's logo, which is a trademark.
    private func berry(_ context: GraphicsContext, x: CGFloat, y: CGFloat) {
        let s = size / 100
        func dot(_ dx: CGFloat, _ dy: CGFloat, _ radius: CGFloat, _ color: Color) {
            context.fill(Path(ellipseIn: CGRect(x: (x + dx - radius) * s, y: (y + dy - radius) * s, width: 2 * radius * s, height: 2 * radius * s)), with: .color(color))
        }
        let red = Color(red: 0.86, green: 0.16, blue: 0.33), deep = Color(red: 0.67, green: 0.08, blue: 0.25)
        let rows: [(CGFloat, [CGFloat])] = [(-5, [-7.5, -2.5, 2.5, 7.5]), (0, [-9, -4.5, 0, 4.5, 9]), (5, [-6.6, -2.2, 2.2, 6.6]), (9.6, [-4, 0, 4]), (13, [0])]
        for (dy, columns) in rows { for dx in columns { dot(dx, dy, 4.1, deep) } }
        for (dy, columns) in rows { for dx in columns { dot(dx - 0.3, dy - 0.4, 2.7, red) } }
        for (angle, length) in [(-150.0, 11.0), (-118, 10), (-62, 10), (-30, 11)] {
            var leaf = Path()
            leaf.move(to: .zero)
            leaf.addQuadCurve(to: CGPoint(x: length * s, y: 0), control: CGPoint(x: length * 0.5 * s, y: -5 * s))
            leaf.addQuadCurve(to: .zero, control: CGPoint(x: length * 0.5 * s, y: 5 * s))
            let place = CGAffineTransform(translationX: x * s, y: (y - 6.5) * s).rotated(by: angle * .pi / 180)
            context.fill(leaf.applying(place), with: .color(Color(red: 0.45, green: 0.78, blue: 0.3)))
        }
    }

    private func pins(_ box: (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, Color) -> Void, x: CGFloat, y: CGFloat, count: Int) {
        box(x, y, CGFloat(count) * 3 + 1, 6.4, 0.8, Self.dark)
        for i in 0..<count {
            for row in 0..<2 { box(x + 1.2 + CGFloat(i) * 3, y + 1.1 + CGFloat(row) * 2.7, 1.5, 1.5, 0.2, Color(red: 0.85, green: 0.7, blue: 0.35)) }
        }
    }
}

#if DEBUG
#Preview {
    let all: [(MachineKind, String)] = [
        (.raspberryPi(.standard), "Raspberry Pi 4"), (.raspberryPi(.standard), "Raspberry Pi 5"), (.raspberryPi(.zero), ""),
        (.raspberryPi(.keyboard), ""), (.board, ""), (.laptop, ""), (.mini, ""), (.desktop, ""), (.nas, ""), (.server, ""),
        (.virtual, ""), (.container, ""),
    ]
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130))]) {
        ForEach(all.indices, id: \.self) { MachineDrawing(kind: all[$0].0, model: all[$0].1, size: 120) }
    }
    .padding()
}
#endif
