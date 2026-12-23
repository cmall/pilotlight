import AppKit
import UniformTypeIdentifiers

/// The product pictures macOS itself uses (Finder's sidebar, AirDrop). Nothing
/// of Apple's is copied into the app.
enum MacPictures {
    private static var images: [String: NSImage] = [:]

    /// nil for a model this version of macOS doesn't know.
    static func image(model: String) -> NSImage? {
        if let image = images[model] { return image }
        guard model.contains("Mac"),
              let type = UTType(tag: model, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil),
              !type.isDynamic else { return nil }
        let image = NSWorkspace.shared.icon(for: type)
        images[model] = image
        return image
    }

    /// This Mac, in its own colour.
    static var thisMac: NSImage? { NSImage(named: NSImage.computerName) }

    static func png(_ image: NSImage, pixels: Int = 384) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        context.flushGraphics()
        return rep.representation(using: .png, properties: [:])
    }
}
