import Observation
import SwiftUI

/// The picture at the place being scrubbed to. From the server's video preview thumbnails
/// (Plex: the library's «Generate video preview thumbnails»); without them, or the server,
/// nothing shows. A view of its own, so only it redraws.
@MainActor
@Observable
final class SeekPreviewModel {
    private(set) var image: UIImage?
    /// Plex keeps one every few seconds: asking closer than this gives the same picture.
    private static let step = 5.0
    @ObservationIgnored private let cache: NSCache<NSNumber, UIImage> = {
        let cache = NSCache<NSNumber, UIImage>()
        cache.countLimit = 120
        return cache
    }()
    @ObservationIgnored private var wanted: Int?
    @ObservationIgnored private var working = false
    @ObservationIgnored private var partID: Int?
    /// A few pictures missing in a row: this file has none (no more requests for it).
    @ObservationIgnored private var misses = 0

    /// One request at a time, always for the newest place (dragging asks for many).
    func show(_ seconds: Double, of item: PlexItem, client: PlexServerClient) {
        guard let part = item.primaryPart, part.hasPreviews, let id = part.id else { image = nil; return }
        if id != partID {
            partID = id
            cache.removeAllObjects()
            misses = 0
            image = nil
        }
        guard misses < 3 else { return }
        wanted = Int(seconds / Self.step)
        guard !working else { return }
        working = true
        Task {
            while let slot = wanted, let part = partID {
                wanted = nil
                if let known = cache.object(forKey: NSNumber(value: slot)) { image = known; continue }
                let loaded = await Self.load(client: client, part: part, ms: Int(Double(slot) * Self.step * 1000))
                // Another episode meanwhile.
                guard part == partID else { continue }
                if let loaded {
                    misses = 0
                    cache.setObject(loaded, forKey: NSNumber(value: slot))
                    image = loaded
                } else {
                    misses += 1
                }
            }
            working = false
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        return URLSession(configuration: config)
    }()

    private nonisolated static func load(client: PlexServerClient, part: Int, ms: Int) async -> UIImage? {
        guard let url = client.url("/library/parts/\(part)/indexes/sd/\(ms)", includeToken: true),
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return UIImage(data: data)
    }
}

/// Over the bar, following the place scrubbed to (kept on screen). Lives in the bar's width.
struct SeekPreview: View {
    let session: PlayerSession
    let width: CGFloat
    @State private var model = SeekPreviewModel()

    var body: some View {
        GeometryReader { geo in
            if let target = session.scrubPosition, session.duration > 0 {
                Group {
                    if let image = model.image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: width)
                            .clipShape(RoundedRectangle(cornerRadius: width / 24, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: width / 24, style: .continuous)
                                .strokeBorder(.white.opacity(0.7), lineWidth: 1.5))
                            .shadow(color: .black.opacity(0.5), radius: 10)
                    }
                }
                .frame(width: width, height: geo.size.height, alignment: .bottom)
                .offset(x: min(max(0, geo.size.width * target / session.duration - width / 2), max(0, geo.size.width - width)))
                .onChange(of: target, initial: true) { _, seconds in
                    model.show(seconds, of: session.item, client: session.client)
                }
            }
        }
        .frame(height: width * 0.75)
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
    }
}
