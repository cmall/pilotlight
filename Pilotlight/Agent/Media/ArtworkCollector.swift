import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Fetches posters from this Mac's own media apps and shrinks them, so monitors
/// get plain images and never a Plex token or API key.
final class ArtworkCollector {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    var onNew: ((Artwork) -> Void)?
    /// Everything the current snapshot refers to, for a monitor that just connected.
    var current: [Artwork] { wanted.compactMap { have[$0] } }

    private var have: [String: Artwork] = [:]
    private var wanted: [String] = []
    private var failed: [String: Date] = [:]
    private var worker: Task<Void, Never>?

    func update(_ snapshot: MediaSnapshot, endpoints: [ServiceEndpoint]) {
        wanted = snapshot.artworkKeys
        let keep = Set(wanted)
        have = have.filter { keep.contains($0.key) }
        failed = failed.filter { keep.contains($0.key) && Date().timeIntervalSince($0.value) < 3_600 }
        guard worker == nil else { return }
        worker = Task { [weak self] in
            await self?.fetchMissing(endpoints)
            self?.worker = nil
        }
    }

    private func fetchMissing(_ endpoints: [ServiceEndpoint]) async {
        for key in wanted where have[key] == nil && failed[key] == nil {
            var image: Data?
            for request in Self.requests(for: key, endpoints: endpoints) where image == nil {
                image = await Self.fetch(request, wide: key.hasPrefix(Artwork.widePrefix))
            }
            if let image {
                let artwork = Artwork(key: key, jpeg: image)
                have[key] = artwork
                onNew?(artwork)
            } else {
                failed[key] = Date()
            }
        }
    }

    nonisolated static func requests(for key: String, endpoints: [ServiceEndpoint]) -> [URLRequest] {
        var path = key
        if path.hasPrefix(Artwork.widePrefix) { path.removeFirst(Artwork.widePrefix.count) }
        if path.hasPrefix("/library/") {
            return endpoints.filter { $0.kind == .plex }.map { PlexClient.request($0, path) }
        }
        let parts = path.split(separator: "/")
        guard parts.count == 2, let kind = ServiceKind(rawValue: String(parts[0])), let id = Int(parts[1]) else { return [] }
        return endpoints.filter { $0.kind == kind }.flatMap { endpoint in
            ["poster-500.jpg", "poster.jpg"].map { ArrClient.request(endpoint, "/api/v3/mediacover/\(id)/\($0)") }
        }
    }

    nonisolated private static func fetch(_ request: URLRequest, wide: Bool) async -> Data? {
        guard let (data, response) = try? await MediaHTTP.session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 20_000_000 else { return nil }
        return shrink(data, longestSide: wide ? 640 : 450)
    }

    /// Re-encodes as a small JPEG, which also drops anything that isn't a picture.
    nonisolated static func shrink(_ data: Data, longestSide: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: longestSide,
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
