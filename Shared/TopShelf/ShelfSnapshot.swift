import Foundation

/// What the Apple TV Top Shelf shows: written by the app, read by the extension (TopShelf/),
/// through the App Group. Pictures are files next to it: the extension has no Plex token.
/// Without the App Group (the release build has none) there is no folder, and nothing is written.
struct ShelfSnapshot: Codable {
    struct Item: Codable {
        let ratingKey: String
        let title: String
        let progress: Double?
        let image: String
    }

    let profileID: String
    let items: [Item]

    static let group = "group.com.fahad00x.lumen"

    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("Library/Caches/TopShelf", isDirectory: true)
    }

    static var file: URL? { folder?.appendingPathComponent("shelf.json") }

    static func read() -> ShelfSnapshot? {
        file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(ShelfSnapshot.self, from: $0) }
    }

    /// lumen://play/<ratingKey>?profile=<id>
    static func link(_ ratingKey: String, profile: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "lumen"
        parts.host = "play"
        parts.path = "/" + ratingKey
        parts.queryItems = [URLQueryItem(name: "profile", value: profile)]
        return parts.url
    }

    static func target(of url: URL) -> (ratingKey: String, profile: String)? {
        guard url.scheme == "lumen", url.host == "play",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let profile = parts.queryItems?.first(where: { $0.name == "profile" })?.value else { return nil }
        let key = url.lastPathComponent
        guard !key.isEmpty, key.allSatisfy(\.isNumber) else { return nil }
        return (key, profile)
    }
}
