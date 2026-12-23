import CryptoKit
import SwiftUI

/// Posters received from the Macs, kept on disk so they're there at launch.
@Observable
final class ArtworkStore {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    static let shared = ArtworkStore()
    private static let limit = 200

    private var images: [String: Image] = [:]
    @ObservationIgnored private let folder = URL.cachesDirectory.appending(path: "Pilotlight/artwork")

    private init() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let newest = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }.map(\.0)
        for file in newest.prefix(Self.limit) { images[file.lastPathComponent] = (try? Data(contentsOf: file)).flatMap(Image.init(imageData:)) }
        for file in newest.dropFirst(Self.limit) { try? FileManager.default.removeItem(at: file) }
    }

    func store(_ artwork: Artwork, from server: String) {
        let name = Self.name(artwork.key, server)
        guard images[name] == nil, artwork.jpeg.count < 500_000, let image = Image(imageData: artwork.jpeg) else { return }
        images[name] = image
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? artwork.jpeg.write(to: folder.appending(path: name), options: .atomic)
    }

    func image(_ key: String?, from server: String) -> Image? {
        key.flatMap { images[Self.name($0, server)] }
    }

    private static func name(_ key: String, _ server: String) -> String {
        SHA256.hash(data: Data("\(server)|\(key)".utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

extension Image {
    init?(imageData: Data) {
        #if os(macOS)
        guard let image = NSImage(data: imageData) else { return nil }
        self.init(nsImage: image)
        #else
        guard let image = UIImage(data: imageData) else { return nil }
        self.init(uiImage: image)
        #endif
    }
}

/// A 2:3 poster, or the title on a plain tile when there isn't one.
struct PosterView: View {
    let artwork: String?
    let server: String
    let title: String
    var symbol = "film"
    let width: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: max(4, width * 0.055), style: .continuous)
        ZStack {
            if let image = ArtworkStore.shared.image(artwork, from: server) {
                image.resizable().interpolation(.high).scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
                VStack(spacing: 6) {
                    Image(systemName: symbol).font(.system(size: width * 0.24))
                    if width >= 90 { Text(title).font(.caption.weight(.medium)).multilineTextAlignment(.center).lineLimit(3) }
                }
                .foregroundStyle(.secondary)
                .padding(6)
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
        .accessibilityHidden(true)
    }
}
