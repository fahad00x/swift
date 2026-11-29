import SwiftUI

/// A library's «المجموعات» and «قوائم التشغيل» on the iPhone / iPad, as on the Apple TV.

/// A collection or a playlist, opened on its titles.
struct ContainerRoute: Hashable {
    let title: String
    let path: String

    init(_ item: PlexItem) {
        title = item.title
        if let key = item.key, key.hasPrefix("/") {
            path = key
        } else {
            path = item.type == "playlist" ? "/playlists/\(item.ratingKey)/items" : "/library/collections/\(item.ratingKey)/children"
        }
    }

    /// The titles in it this profile may see.
    @MainActor
    func items(_ client: PlexServerClient, filter: ContentFilter) async -> [PlexItem] {
        var found: [PlexItem] = []
        // All of it: a long playlist comes in pages.
        while true {
            let page = await client.listing(path, start: found.count)
            found += page
            if page.count < 120 || found.count >= 2000 { break }
        }
        return await filter.resolve(found.filter { !$0.isContainer }, client: client)
    }
}

extension PlexItem {
    var isContainer: Bool { type == "collection" || type == "playlist" }
}

/// A grid of collections or playlists.
struct ContainerGrid: View {
    let client: PlexServerClient
    let path: String
    var query: [(String, String)] = []
    let emptyTitle: String

    @Environment(\.contentFilter) private var filter
    @Environment(ProfileStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var items: [PlexItem] = []
    @State private var loaded = false

    var body: some View {
        let metrics = Metrics(sizeClass)
        VStack(spacing: 16) {
            if items.isEmpty {
                if loaded {
                    ContentUnavailableView(emptyTitle, systemImage: "square.stack").padding(.top, 40)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            LazyVGrid(columns: [metrics.gridColumn], alignment: .center, spacing: metrics.isWide ? 26 : 18) {
                ForEach(items) { item in
                    NavigationLink(value: ContainerRoute(item)) { card(item) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, metrics.margin)
        }
        .task(id: filter.signature) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .libraryShouldRefresh)) { _ in Task { await load() } }
    }

    private func card(_ item: PlexItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color(white: 0.13)
                Image(systemName: item.type == "playlist" ? "list.and.film" : "square.stack")
                    .font(.title)
                    .foregroundStyle(.white.opacity(0.2))
                RemoteImage(url: client.posterURL(item))
            }
            .aspectRatio(item.type == "playlist" ? 1 : 2 / 3, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(item.title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .contentShape(Rectangle())
    }

    private func load() async {
        let found = await client.listing(path, query, size: 500)
        guard store.activeProfile?.isKids == true else {
            items = found
            loaded = true
            return
        }
        // A kids profile doesn't even see the name of one with nothing for it.
        var allowed: [PlexItem] = []
        for item in found {
            guard !Task.isCancelled else { return }
            if await !ContainerRoute(item).items(client, filter: filter).isEmpty { allowed.append(item) }
        }
        items = allowed
        loaded = true
    }
}

/// The titles of a collection or a playlist.
struct ContainerPage: View {
    let client: PlexServerClient
    let route: ContainerRoute

    @Environment(\.contentFilter) private var filter
    @State private var items: [PlexItem] = []
    @State private var loaded = false

    var body: some View {
        ScrollView {
            if items.isEmpty {
                if loaded {
                    ContentUnavailableView("لا توجد عناصر", systemImage: "tray").padding(.top, 80)
                } else {
                    ProgressView().padding(.top, 80)
                }
            }
            PosterGrid(items: items, client: client).padding(.vertical, 8)
        }
        .firmTopEdge()
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: filter.signature) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .libraryShouldRefresh)) { _ in Task { await load() } }
    }

    private func load() async {
        let found = await route.items(client, filter: filter)
        guard !Task.isCancelled else { return }
        // The same title twice in a playlist: once in the grid.
        var seen = Set<String>()
        items = found.filter { seen.insert($0.ratingKey).inserted }
        loaded = true
    }
}
