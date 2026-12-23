import SwiftUI

/// Pictures received from other machines, and on a Mac the system's own.
@Observable
final class DevicePictures {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    static let shared = DevicePictures()

    private var images: [String: Image] = [:]
    @ObservationIgnored private var stored: [String: Data] = [:]
    @ObservationIgnored private let folder = URL.cachesDirectory.appending(path: "Pilotlight/devices")

    private init() {
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: file) else { continue }
            images[file.lastPathComponent] = Self.decode(data)
            stored[file.lastPathComponent] = data
        }
    }

    func store(_ picture: DevicePicture) {
        let key = Self.fileName(picture.agentID ?? picture.model)
        guard !key.isEmpty, picture.png.count < 1_000_000, stored[key] != picture.png,
              let image = Self.decode(picture.png) else { return }
        images[key] = image
        stored[key] = picture.png
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? picture.png.write(to: folder.appending(path: key), options: .atomic)
    }

    func image(id: String, info: HostInfo) -> Image? {
        if let image = images[Self.fileName(id)] { return image }
        #if os(macOS)
        return info.isLinux ? nil : MacPictures.image(model: info.model).map(Image.init(nsImage:))
        #else
        return images[Self.fileName(info.model)]
        #endif
    }

    private static func fileName(_ key: String) -> String {
        String(key.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "," || $0 == "-") }.prefix(64))
    }

    private static func decode(_ data: Data) -> Image? {
        #if os(macOS)
        NSImage(data: data).map(Image.init(nsImage:))
        #else
        UIImage(data: data).map(Image.init(uiImage:))
        #endif
    }
}

/// What the machine looks like, dimmed when it isn't there.
struct DevicePictureView: View {
    let server: Server
    var size: CGFloat = 64

    var body: some View {
        Group {
            if let info = server.info, let image = DevicePictures.shared.image(id: server.id, info: info) {
                image.resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: server.info?.symbol ?? "server.rack")
                    .font(.system(size: size * 0.36, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: size * 0.78, height: size * 0.62)
                    .background(Color(white: 0.36),
                                in: RoundedRectangle(cornerRadius: size * 0.13))
            }
        }
        .frame(width: size, height: size)
        .saturation(server.isOnline ? 1 : 0)
        .opacity(server.isOnline ? 1 : 0.5)
        .accessibilityHidden(true)
    }
}
