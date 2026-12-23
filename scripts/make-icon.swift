// Renders a 1024x1024 app icon concept.
// Usage: swiftc -O scripts/make-icon.swift -o make-icon && ./make-icon <concept> out.png [ios]
import AppKit

let size: CGFloat = 1024
let args = CommandLine.arguments
let concept = args.count > 1 ? args[1] : "orbit"
let out = args.count > 2 ? args[2] : "icon.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
let space = CGColorSpaceCreateDeviceRGB()

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a).cgColor
}
func hex(_ v: UInt32, _ a: CGFloat = 1) -> CGColor {
    rgb(CGFloat((v >> 16) & 0xff) / 255, CGFloat((v >> 8) & 0xff) / 255, CGFloat(v & 0xff) / 255, a)
}
func linear(_ colors: [CGColor], from: CGPoint, to: CGPoint, locations: [CGFloat]? = nil) {
    let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
func radial(_ colors: [CGColor], center: CGPoint, radius: CGFloat, focus: CGPoint? = nil, locations: [CGFloat]? = nil) {
    let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)!
    ctx.drawRadialGradient(g, startCenter: focus ?? center, startRadius: 0, endCenter: center, endRadius: radius,
                           options: [.drawsAfterEndLocation])
}

// macOS icon grid: 824pt body, centred, continuous-ish corners.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let ios = args.count > 3 && args[3] == "ios"
if ios {
    // iOS wants a full-bleed square and rounds it itself: scale the body to fill the canvas.
    ctx.scaleBy(x: size / body.width, y: size / body.height)
    ctx.translateBy(x: -body.minX, y: -body.minY)
}
let bodyPath = ios ? CGPath(rect: body, transform: nil) : CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0, 0, 0.35))
ctx.addPath(bodyPath); ctx.setFillColor(rgb(0, 0, 0)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()

let c = CGPoint(x: 512, y: 512)

/// A heartbeat blip along the x axis, centred on 0, for a line of half-width `w`.
func blip(_ path: CGMutablePath, transform t: CGAffineTransform, w: CGFloat, h: CGFloat) {
    let pts: [(CGFloat, CGFloat)] = [(-w, 0), (-0.30 * w, 0), (-0.18 * w, 0.35 * h), (-0.04 * w, -h),
                                     (0.10 * w, 0.75 * h), (0.20 * w, 0), (w, 0)]
    path.move(to: CGPoint(x: pts[0].0, y: pts[0].1).applying(t))
    for p in pts.dropFirst() { path.addLine(to: CGPoint(x: p.0, y: p.1).applying(t)) }
}

switch concept {
case "orbit":
    // A ringed planet whose ring carries a heartbeat: "watching over" your machines.
    linear([hex(0x2B1055), hex(0x7A2E6E), hex(0xF2784B)], from: CGPoint(x: 200, y: 924), to: CGPoint(x: 824, y: 100),
           locations: [0, 0.55, 1])
    // Stars
    for (x, y, r) in [(250.0, 780.0, 5.0), (330, 690, 3), (760, 820, 4), (820, 700, 3), (210, 420, 3), (800, 330, 4)] {
        ctx.setFillColor(rgb(1, 1, 1, 0.7)); ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }
    let tilt = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: -0.32)
    let ringRX: CGFloat = 380, ringRY: CGFloat = 105
    func ringHalf(front: Bool) -> CGMutablePath {
        let p = CGMutablePath()
        let start: CGFloat = front ? .pi : 0, end: CGFloat = front ? 2 * .pi : .pi
        let steps = 120
        for i in 0...steps {
            let a = start + (end - start) * CGFloat(i) / CGFloat(steps)
            var pt = CGPoint(x: ringRX * cos(a), y: ringRY * sin(a))
            if front {
                // Heartbeat spike near the front-centre of the ring.
                let u = (pt.x + 40) / 150 // -1...1 over the blip
                if abs(u) < 1 {
                    let shape: CGFloat = u < -0.4 ? 0 : u < -0.1 ? -70 * (u + 0.4) / 0.3
                        : u < 0.25 ? -70 + 230 * (u + 0.1) / 0.35 : u < 0.55 ? 160 - 260 * (u - 0.25) / 0.3 : u < 0.8 ? -100 + 100 * (u - 0.55) / 0.25 : 0
                    pt.y += shape
                }
            }
            if i == 0 { p.move(to: pt.applying(tilt)) } else { p.addLine(to: pt.applying(tilt)) }
        }
        return p
    }
    let ringColor = hex(0xFFE3A3)
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.addPath(ringHalf(front: false)); ctx.setStrokeColor(rgb(1, 0.89, 0.64, 0.55)); ctx.setLineWidth(26); ctx.strokePath()
    // Planet
    let planetR: CGFloat = 215
    let planetRect = CGRect(x: c.x - planetR, y: c.y - planetR, width: 2 * planetR, height: 2 * planetR)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 60, color: hex(0xFFB36B, 0.6))
    ctx.addEllipse(in: planetRect); ctx.setFillColor(hex(0xF6A05A)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState(); ctx.addEllipse(in: planetRect); ctx.clip()
    radial([hex(0xFFF1C9), hex(0xF8A65C), hex(0xB8456A)], center: CGPoint(x: c.x + 40, y: c.y - 30), radius: planetR * 1.25,
           focus: CGPoint(x: c.x - 80, y: c.y + 90), locations: [0, 0.45, 1])
    ctx.restoreGState()
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 26, color: hex(0xFFE9B0, 0.9))
    ctx.addPath(ringHalf(front: true)); ctx.setStrokeColor(ringColor); ctx.setLineWidth(30); ctx.strokePath()
    ctx.restoreGState()

case "mesh":
    // Three Macs keeping an eye on each other: nodes joined by lines, one pinging.
    linear([hex(0x1C1F26), hex(0x2D333F)], from: CGPoint(x: 0, y: 924), to: CGPoint(x: 0, y: 100))
    radial([hex(0x3BE8B0, 0.22), hex(0x3BE8B0, 0)], center: CGPoint(x: 512, y: 620), radius: 420)
    let nodes = [CGPoint(x: 512, y: 735), CGPoint(x: 300, y: 355), CGPoint(x: 724, y: 355)]
    ctx.setLineCap(.round)
    for (a, b) in [(0, 1), (1, 2), (2, 0)] {
        ctx.move(to: nodes[a]); ctx.addLine(to: nodes[b])
        ctx.setStrokeColor(rgb(1, 1, 1, 0.22)); ctx.setLineWidth(14); ctx.strokePath()
    }
    // Pulses travelling along two edges
    for (a, b, t) in [(0, 1, 0.45), (0, 2, 0.62)] as [(Int, Int, CGFloat)] {
        let p = CGPoint(x: nodes[a].x + (nodes[b].x - nodes[a].x) * t, y: nodes[a].y + (nodes[b].y - nodes[a].y) * t)
        ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 22, color: hex(0x3BE8B0))
        ctx.setFillColor(hex(0xB6FFE6)); ctx.fillEllipse(in: CGRect(x: p.x - 17, y: p.y - 17, width: 34, height: 34))
        ctx.restoreGState()
    }
    // Ping rings around the top node
    for (r, a) in [(150.0, 0.35), (205, 0.18), (260, 0.08)] {
        ctx.addEllipse(in: CGRect(x: nodes[0].x - r, y: nodes[0].y - r, width: 2 * r, height: 2 * r))
        ctx.setStrokeColor(hex(0x3BE8B0, a)); ctx.setLineWidth(10); ctx.strokePath()
    }
    for (i, n) in nodes.enumerated() {
        let s: CGFloat = 190
        let rect = CGRect(x: n.x - s / 2, y: n.y - s / 2, width: s, height: s)
        let p = CGPath(roundedRect: rect, cornerWidth: 46, cornerHeight: 46, transform: nil)
        ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0, 0, 0, 0.5))
        ctx.addPath(p); ctx.setFillColor(hex(0xD9DDE3)); ctx.fillPath(); ctx.restoreGState()
        ctx.saveGState(); ctx.addPath(p); ctx.clip()
        linear([hex(0xF4F6F8), hex(0xB9BFC8)], from: CGPoint(x: rect.minX, y: rect.maxY), to: CGPoint(x: rect.maxX, y: rect.minY))
        ctx.restoreGState()
        // Status light
        let led = i == 0 ? hex(0x3BE8B0) : hex(0x3BE8B0)
        ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 14, color: led)
        ctx.setFillColor(led); ctx.fillEllipse(in: CGRect(x: n.x - 13, y: n.y - 13, width: 26, height: 26)); ctx.restoreGState()
    }

case "puck":
    // A top-down server "puck" with a pulse etched into it, on a bold gradient.
    linear([hex(0x0B7BFF), hex(0x6A3DF0), hex(0xE0368C)], from: CGPoint(x: 100, y: 924), to: CGPoint(x: 924, y: 100),
           locations: [0, 0.5, 1])
    let s: CGFloat = 560
    let rect = CGRect(x: c.x - s / 2, y: c.y - s / 2 + 10, width: s, height: s)
    let puck = CGPath(roundedRect: rect, cornerWidth: 130, cornerHeight: 130, transform: nil)
    ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -26), blur: 50, color: rgb(0.05, 0, 0.2, 0.55))
    ctx.addPath(puck); ctx.setFillColor(hex(0xDADDE3)); ctx.fillPath(); ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(puck); ctx.clip()
    linear([hex(0xFFFFFF), hex(0xE3E6EC), hex(0xB8BEC9)], from: CGPoint(x: rect.minX, y: rect.maxY),
           to: CGPoint(x: rect.maxX, y: rect.minY), locations: [0, 0.5, 1])
    // Brushed sheen
    radial([rgb(1, 1, 1, 0.7), rgb(1, 1, 1, 0)], center: CGPoint(x: rect.minX + 160, y: rect.maxY - 140), radius: 300)
    ctx.restoreGState()
    ctx.addPath(puck); ctx.setStrokeColor(rgb(1, 1, 1, 0.8)); ctx.setLineWidth(4); ctx.strokePath()
    // Engraved pulse with a coloured glow
    let line = CGMutablePath()
    blip(line, transform: CGAffineTransform(translationX: c.x, y: c.y + 10), w: 200, h: 150)
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 28, color: hex(0x7B5CFF, 0.9))
    ctx.addPath(line); ctx.setStrokeColor(hex(0x5B3DF5)); ctx.setLineWidth(34); ctx.strokePath(); ctx.restoreGState()
    ctx.addPath(line); ctx.setStrokeColor(hex(0x8F7BFF)); ctx.setLineWidth(12); ctx.strokePath()
    // Status LED
    ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 16, color: hex(0x35E089))
    ctx.setFillColor(hex(0x35E089)); ctx.fillEllipse(in: CGRect(x: c.x - 12, y: rect.minY + 52, width: 24, height: 24))
    ctx.restoreGState()

case "orrery":
    // Machines in orbit around a warm centre; one ringed planet, one comet.
    linear([hex(0x0E1630), hex(0x1D2B55)], from: CGPoint(x: 0, y: 924), to: CGPoint(x: 0, y: 100))
    radial([hex(0xFFC870, 0.35), hex(0xFFC870, 0)], center: c, radius: 330)
    let tiltT = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: 0.22)
    let orbits: [(CGFloat, CGFloat)] = [(170, 0.0), (260, 2.2), (350, 4.1)]
    for (r, _) in orbits {
        ctx.saveGState(); ctx.concatenate(tiltT)
        ctx.addEllipse(in: CGRect(x: -r, y: -r * 0.48, width: 2 * r, height: 2 * r * 0.48))
        ctx.setStrokeColor(hex(0xE9C27A, 0.55)); ctx.setLineWidth(7); ctx.strokePath()
        ctx.restoreGState()
    }
    // Sun
    ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 50, color: hex(0xFFB347))
    ctx.setFillColor(hex(0xFFD27A)); ctx.fillEllipse(in: CGRect(x: c.x - 70, y: c.y - 70, width: 140, height: 140))
    ctx.restoreGState()
    func planet(_ r: CGFloat, _ a: CGFloat) -> CGPoint {
        CGPoint(x: r * cos(a), y: r * 0.48 * sin(a)).applying(tiltT)
    }
    // Inner planet
    let p1 = planet(170, 5.3)
    ctx.setFillColor(hex(0x7FD6FF)); ctx.fillEllipse(in: CGRect(x: p1.x - 30, y: p1.y - 30, width: 60, height: 60))
    // Ringed planet
    let p2 = planet(260, 2.5)
    ctx.setFillColor(hex(0xF4A261)); ctx.fillEllipse(in: CGRect(x: p2.x - 42, y: p2.y - 42, width: 84, height: 84))
    ctx.saveGState(); ctx.translateBy(x: p2.x, y: p2.y); ctx.rotate(by: -0.35)
    ctx.addEllipse(in: CGRect(x: -78, y: -18, width: 156, height: 36)); ctx.setStrokeColor(hex(0xFFE3B3)); ctx.setLineWidth(9); ctx.strokePath()
    ctx.restoreGState()
    // Comet with a tail
    let p3 = planet(350, 0.55)
    ctx.saveGState()
    let tail = CGMutablePath(); tail.move(to: CGPoint(x: p3.x + 6, y: p3.y + 26)); tail.addLine(to: CGPoint(x: p3.x + 200, y: p3.y + 150))
    tail.addLine(to: CGPoint(x: p3.x + 26, y: p3.y - 10)); tail.closeSubpath()
    ctx.addPath(tail); ctx.clip()
    linear([hex(0xBFF3FF, 0.9), hex(0xBFF3FF, 0)], from: p3, to: CGPoint(x: p3.x + 200, y: p3.y + 150))
    ctx.restoreGState()
    ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 20, color: hex(0xBFF3FF))
    ctx.setFillColor(hex(0xEFFFFF)); ctx.fillEllipse(in: CGRect(x: p3.x - 26, y: p3.y - 26, width: 52, height: 52)); ctx.restoreGState()

case "vigil", "pilot":
    // A single flame that stays lit while everything's well.
    let pilot = concept == "pilot"
    if pilot {
        linear([hex(0x15171C), hex(0x2A2F38)], from: CGPoint(x: 0, y: 924), to: CGPoint(x: 0, y: 100))
    } else {
        linear([hex(0x120F2A), hex(0x2C1A3F), hex(0x4A2238)], from: CGPoint(x: 0, y: 924), to: CGPoint(x: 0, y: 100), locations: [0, 0.6, 1])
    }
    let glow = pilot ? hex(0x4AA8FF) : hex(0xFFB14A)
    radial([pilot ? hex(0x4AA8FF, 0.35) : hex(0xFFB14A, 0.45), rgb(0, 0, 0, 0)], center: CGPoint(x: c.x, y: c.y - 10), radius: 380)
    func flame(bottom b: CGPoint, w: CGFloat, h: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: b.x, y: b.y + h))
        p.addCurve(to: CGPoint(x: b.x + w / 2, y: b.y + 0.32 * h), control1: CGPoint(x: b.x + 0.06 * w, y: b.y + 0.78 * h),
                   control2: CGPoint(x: b.x + w / 2, y: b.y + 0.62 * h))
        p.addCurve(to: CGPoint(x: b.x, y: b.y), control1: CGPoint(x: b.x + w / 2, y: b.y + 0.10 * h), control2: CGPoint(x: b.x + 0.28 * w, y: b.y))
        p.addCurve(to: CGPoint(x: b.x - w / 2, y: b.y + 0.32 * h), control1: CGPoint(x: b.x - 0.28 * w, y: b.y), control2: CGPoint(x: b.x - w / 2, y: b.y + 0.10 * h))
        p.addCurve(to: CGPoint(x: b.x, y: b.y + h), control1: CGPoint(x: b.x - w / 2, y: b.y + 0.62 * h), control2: CGPoint(x: b.x - 0.06 * w, y: b.y + 0.78 * h))
        return p
    }
    let base = CGPoint(x: c.x, y: pilot ? 300 : 330)
    let outer = flame(bottom: base, w: pilot ? 250 : 270, h: pilot ? 440 : 470)
    ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 70, color: glow)
    ctx.addPath(outer); ctx.setFillColor(glow); ctx.fillPath(); ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(outer); ctx.clip()
    if pilot {
        linear([hex(0x1E5BFF), hex(0x47B5FF), hex(0xC9ECFF)], from: CGPoint(x: 0, y: base.y), to: CGPoint(x: 0, y: base.y + 440), locations: [0, 0.5, 1])
    } else {
        linear([hex(0xE2532D), hex(0xFF9D3B), hex(0xFFE7A8)], from: CGPoint(x: 0, y: base.y + 470), to: CGPoint(x: 0, y: base.y), locations: [0, 0.45, 1])
    }
    ctx.restoreGState()
    let inner = flame(bottom: CGPoint(x: base.x, y: base.y + 30), w: pilot ? 110 : 120, h: pilot ? 210 : 230)
    ctx.addPath(inner); ctx.setFillColor(pilot ? hex(0xE8F6FF, 0.9) : hex(0xFFF6DA, 0.95)); ctx.fillPath()
    if !pilot {
        // Wick and candle top
        ctx.setFillColor(hex(0x2A1A22)); ctx.fill(CGRect(x: c.x - 7, y: base.y - 40, width: 14, height: 60))
        let candle = CGPath(roundedRect: CGRect(x: c.x - 150, y: 60, width: 300, height: base.y - 100), cornerWidth: 30, cornerHeight: 30, transform: nil)
        ctx.saveGState(); ctx.addPath(candle); ctx.clip()
        linear([hex(0xF7EBDD), hex(0xD9C3AE)], from: CGPoint(x: c.x - 150, y: 0), to: CGPoint(x: c.x + 150, y: 0))
        ctx.restoreGState()
    } else {
        // Burner
        let burner = CGPath(roundedRect: CGRect(x: c.x - 170, y: 230, width: 340, height: 52), cornerWidth: 26, cornerHeight: 26, transform: nil)
        ctx.addPath(burner); ctx.setFillColor(hex(0x8E96A3)); ctx.fillPath()
    }

case "hum":
    // Ripples from a steady source: the low hum of healthy machines.
    linear([hex(0xC4553A), hex(0xE58C55)], from: CGPoint(x: 200, y: 100), to: CGPoint(x: 824, y: 924))
    let src = CGPoint(x: 330, y: 400)
    ctx.setLineCap(.round)
    for (i, r) in [150.0, 270, 390, 510].enumerated() {
        let start = -0.15 + 0.02 * CGFloat(i), end = CGFloat.pi / 2 + 0.15 - 0.02 * CGFloat(i)
        ctx.addArc(center: src, radius: r, startAngle: start, endAngle: end, clockwise: false)
        ctx.setStrokeColor(hex(0xFFF1E0, 1 - 0.2 * CGFloat(i))); ctx.setLineWidth(44 - 6 * CGFloat(i)); ctx.strokePath()
    }
    ctx.setFillColor(hex(0xFFF1E0)); ctx.fillEllipse(in: CGRect(x: src.x - 58, y: src.y - 58, width: 116, height: 116))

case "firefly":
    // A few lights in the dark, each one a machine; all glowing means all's well.
    linear([hex(0x07140F), hex(0x123326)], from: CGPoint(x: 0, y: 924), to: CGPoint(x: 0, y: 100))
    // Grass silhouettes
    ctx.setFillColor(hex(0x050C09))
    for i in 0..<26 {
        let x = 90 + CGFloat(i) * 34
        let h = 120 + CGFloat((i * 53) % 110)
        let blade = CGMutablePath()
        blade.move(to: CGPoint(x: x - 12, y: 90)); blade.addQuadCurve(to: CGPoint(x: x + CGFloat((i % 3) - 1) * 30, y: 90 + h), control: CGPoint(x: x, y: 90 + h * 0.5))
        blade.addQuadCurve(to: CGPoint(x: x + 12, y: 90), control: CGPoint(x: x + 8, y: 90 + h * 0.4)); ctx.addPath(blade); ctx.fillPath()
    }
    for (x, y, r, a) in [(560.0, 600.0, 46.0, 1.0), (380, 720, 26, 0.9), (700, 470, 30, 0.85), (300, 470, 18, 0.7), (760, 740, 16, 0.6), (470, 380, 14, 0.55)] {
        ctx.saveGState(); ctx.setShadow(offset: .zero, blur: r * 2.4, color: hex(0xD8FF5A, a))
        radial([hex(0xFFFFD0, a), hex(0xD8FF5A, a), hex(0xD8FF5A, 0)], center: CGPoint(x: x, y: y), radius: r * 1.6, locations: [0, 0.4, 1])
        ctx.restoreGState()
    }

case "tide":
    // Load rising and falling like the tide, under a watchful moon.
    linear([hex(0x0B2545), hex(0x13315C), hex(0x1F6F8B)], from: CGPoint(x: 0, y: 924), to: CGPoint(x: 0, y: 100), locations: [0, 0.5, 1])
    ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 40, color: hex(0xF6F0D8, 0.8))
    ctx.setFillColor(hex(0xF6F0D8)); ctx.fillEllipse(in: CGRect(x: 600, y: 660, width: 150, height: 150)); ctx.restoreGState()
    for (i, (base, amp, color)) in [(560.0, 70.0, hex(0x5FD3C7, 0.55)), (450, 60, hex(0x2FB5B0, 0.75)), (330, 50, hex(0x9BF1E2, 0.95))].enumerated() {
        let wave = CGMutablePath()
        wave.move(to: CGPoint(x: 80, y: 80)); wave.addLine(to: CGPoint(x: 80, y: base))
        let phase = CGFloat(i) * 1.3
        for x in stride(from: 80.0, through: 944, by: 8) {
            wave.addLine(to: CGPoint(x: x, y: base + amp * sin(x / 120 + phase)))
        }
        wave.addLine(to: CGPoint(x: 944, y: 80)); wave.closeSubpath()
        ctx.addPath(wave); ctx.setFillColor(color); ctx.fillPath()
    }

default:
    fatalError("unknown concept \(concept)")
}

// Soft top highlight shared by all concepts.
linear([rgb(1, 1, 1, 0.10), rgb(1, 1, 1, 0)], from: CGPoint(x: 0, y: 924), to: CGPoint(x: 0, y: 620))
ctx.restoreGState()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
