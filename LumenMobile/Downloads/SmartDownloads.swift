import Foundation
import Observation

/// «التحميل الذكي» (off until turned on in Settings → «التخزين»): when a downloaded episode has
/// really been played to its end, the next one is downloaded, over Wi-Fi only, and the finished
/// one is deleted if it was downloaded by this feature for the same profile. What the user
/// downloaded is never deleted, nor what was only marked as watched.
@MainActor
enum SmartDownloads {
    static let enabledKey = "downloads.smart"
    static var isOn: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    /// Kept free on the device after the next episode.
    private static let reserve: Int64 = 2_000_000_000

    /// A next episode still to fetch (the server may be out of reach when one ends).
    private struct Pending: Codable, Equatable {
        let episode: String
        let show: String
        let serverID: String
        let profile: String
        let quality: String?
    }

    private static let pendingKey = "downloads.smartPending"
    private static var pending: [Pending] {
        get {
            UserDefaults.standard.data(forKey: pendingKey)
                .flatMap { try? JSONDecoder().decode([Pending].self, from: $0) } ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: pendingKey) }
    }

    /// `item` was played to its end by the active profile.
    static func finished(_ item: PlexItem) {
        guard isOn, item.isEpisode, let show = item.grandparentRatingKey,
              let entry = Downloads.shared.entry(item.ratingKey), entry.state == .done,
              let profile = ProfileStore.shared.activeProfile?.id else { return }
        let next = Pending(episode: item.ratingKey, show: show, serverID: entry.serverID, profile: profile, quality: entry.quality)
        if !pending.contains(next) { pending.append(next) }
        if canDelete(entry, profile: profile) { Downloads.shared.delete(entry.ratingKey) }
        Task { await fetchPending() }
    }

    /// Only a finished copy this feature made, for this profile.
    static func canDelete(_ entry: DownloadEntry, profile: String) -> Bool {
        entry.smartProfile != nil && entry.smartProfile == profile && entry.state == .done
    }

    private static var fetching = false

    /// Also when the server is reached again. Waiting ones of another profile or server stay.
    static func fetchPending() async {
        guard !fetching else { return }
        guard isOn else { pending = []; return }
        fetching = true
        defer { fetching = false }
        for wanted in pending {
            guard isOn, let client = AppSessionClient.current, client.machineIdentifier == wanted.serverID,
                  ProfileStore.shared.activeProfile?.id == wanted.profile else { continue }
            let episodes = await client.allLeaves(wanted.show)
            // Not reached: tried again later.
            guard !episodes.isEmpty else { continue }
            let next = nextEpisode(after: wanted.episode, in: episodes) {
                ProfileStore.shared.state(for: $0)?.watched == true
            }
            if let next, Downloads.shared.entry(next.ratingKey) == nil {
                let quality = wanted.quality.flatMap(PlaybackQuality.init(rawValue:)) ?? .original
                let full = (try? await client.metadata(next.ratingKey)) ?? next
                // No room: waits until there is.
                let size = Downloads.estimatedSize(full, quality: quality) ?? 0
                if let free = Downloads.freeBytes, free - size < reserve { continue }
                await Downloads.shared.download(full, client: client, quality: quality, smartProfile: wanted.profile)
                // Refused (nothing was started): tried again later.
                guard Downloads.shared.entry(next.ratingKey) != nil else { continue }
            }
            pending.removeAll { $0 == wanted }
        }
    }

    /// The first unwatched regular episode after that one.
    static func nextEpisode(after key: String, in episodes: [PlexItem], watched: (String) -> Bool) -> PlexItem? {
        let regular = episodes.filter { $0.parentIndex != 0 }
        guard let index = regular.firstIndex(where: { $0.ratingKey == key }) else { return nil }
        return regular.dropFirst(index + 1).first { !watched($0.ratingKey) }
    }
}
