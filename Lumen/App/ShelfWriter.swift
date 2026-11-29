import SwiftUI
import TVServices
import UIKit

/// Keeps the Top Shelf (see `ShelfSnapshot`) at the active profile's Continue Watching.
/// Everyone in the room sees it, so never for a profile with a PIN or a kids profile: choosing
/// one of those clears it.
@MainActor
enum ShelfWriter {
    private static var work: Task<Void, Never>?
    private static let limit = 10

    static func refresh(client: PlexServerClient?, sections: [PlexDirectory], store: ProfileStore) {
        guard ShelfSnapshot.folder != nil else { return }
        work?.cancel()
        guard let client, let profile = store.activeProfile, !profile.hasPIN, !profile.isKids else {
            // Nobody chosen yet: the last one stays, unless it may no longer be shown.
            if store.activeProfile != nil || !stillAllowed(store) { clear() }
            return
        }
        // Another profile's titles never stay while the new ones load.
        if ShelfSnapshot.read().map({ $0.profileID != profile.id }) == true { clear() }
        work = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            let filter = ContentFilter(profile: profile, sections: sections)
            let found = await UserFeed.continueWatching(store: store, client: client, filter: filter)
            let items = found.filter { !store.isHiddenFromContinue(ContinueActions.key($0)) }
                .mergingCopies(store).prefix(limit)
            await write(Array(items), profile: profile.id, client: client)
        }
    }

    /// The profile on the shelf still exists, with no PIN and not a kids one.
    private static func stillAllowed(_ store: ProfileStore) -> Bool {
        guard let shelf = ShelfSnapshot.read() else { return true }
        return store.profiles.contains { $0.id == shelf.profileID && !$0.hasPIN && !$0.isKids }
    }

    private static func write(_ items: [PlexItem], profile: String, client: PlexServerClient) async {
        guard let folder = ShelfSnapshot.folder, let file = ShelfSnapshot.file else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var saved: [ShelfSnapshot.Item] = []
        for item in items {
            let name = "\(item.ratingKey).jpg"
            let target = folder.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: target.path) {
                guard let url = client.posterURL(item), let image = await ImageLoader.shared.image(for: url),
                      let data = image.jpegData(compressionQuality: 0.85) else { continue }
                guard !Task.isCancelled else { return }
                try? data.write(to: target, options: .atomic)
            }
            let code = ArabicFormat.shortEpisodeCode(season: item.parentIndex, episode: item.index)
            let title = item.isEpisode ? ArabicFormat.joined([item.cardTitle, code].compactMap { $0 }) : item.cardTitle
            saved.append(.init(ratingKey: item.ratingKey, title: title, progress: item.progress, image: name))
        }
        guard !Task.isCancelled, let data = try? JSONEncoder().encode(ShelfSnapshot(profileID: profile, items: saved)) else { return }
        try? data.write(to: file, options: .atomic)
        let keep = Set(saved.map(\.image) + [file.lastPathComponent])
        for old in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !keep.contains(old) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(old))
        }
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    static func clear() {
        work?.cancel()
        guard let folder = ShelfSnapshot.folder, FileManager.default.fileExists(atPath: folder.path) else { return }
        try? FileManager.default.removeItem(at: folder)
        TVTopShelfContentProvider.topShelfContentDidChange()
    }
}

/// Follows the profile, and plays what was chosen on the shelf. Around the whole app.
struct ShelfSync: ViewModifier {
    @Environment(AppSession.self) private var session
    @Environment(ProfileStore.self) private var profiles
    @State private var link: (ratingKey: String, profile: String)?

    private var ready: Bool { if case .ready = session.phase { return true } else { return false } }
    /// Changes with the profile, its PIN and its content.
    private var signature: String {
        "\(ready)|" + (profiles.activeProfile.map { "\($0.id)|\($0.hasPIN)|\($0.isKids)|\($0.contentSignature)" } ?? "")
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: signature, initial: true) { _, _ in
                refresh()
                playLink()
            }
            .onReceive(NotificationCenter.default.publisher(for: .plexPlaybackDidEnd)) { _ in refresh() }
            .onReceive(NotificationCenter.default.publisher(for: .profileDataDidChangeRemotely)) { _ in refresh() }
            .onOpenURL { url in
                link = ShelfSnapshot.target(of: url)
                playLink()
            }
    }

    private func refresh() {
        if case .signedOut = session.phase { ShelfWriter.clear(); return }
        // Not connected yet says nothing about who may be shown.
        guard ready else { return }
        ShelfWriter.refresh(client: session.client, sections: session.sections, store: profiles)
    }

    /// Only as the profile the shelf belongs to, and only what it may still see.
    private func playLink() {
        guard let wanted = link, ready, let client = session.client, let profile = profiles.activeProfile else { return }
        link = nil
        guard wanted.profile == profile.id, !profile.hasPIN, !profile.isKids else { return }
        let filter = ContentFilter(profile: profile, sections: session.sections)
        Task {
            guard let item = await client.item(wanted.ratingKey),
                  let allowed = await filter.resolve([item], client: client).first else { return }
            // Home has to be on screen before a player can open over it.
            try? await Task.sleep(for: .seconds(1))
            guard profiles.activeProfile?.id == wanted.profile else { return }
            await PlaybackManager.shared.play(allowed, client: client)
        }
    }
}
