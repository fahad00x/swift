import SwiftUI

/// «إزالة من متابعة المشاهدة»: hidden until watched again, or with its history deleted too.
@MainActor
enum ContinueActions {
    static func key(_ item: PlexItem) -> String {
        item.isEpisode ? (item.grandparentRatingKey ?? item.ratingKey) : item.ratingKey
    }

    /// When something was last removed (its row then focuses the next card).
    private(set) static var removedAt = Date.distantPast

    static func remove(_ key: String, deletingHistory: Bool, store: ProfileStore) {
        remove([key], deletingHistory: deletingHistory, store: store)
    }

    static func remove(_ keys: [String], deletingHistory: Bool, store: ProfileStore) {
        removedAt = Date()
        apply(keys, deletingHistory: deletingHistory, store: store)
        // The row shows a title's copies as one card: the others go with it.
        let profile = store.activeProfile?.id
        Task {
            let copies = await LocalLibrary.shared.otherCopies(of: keys)
            guard !copies.isEmpty, store.activeProfile?.id == profile else { return }
            apply(copies, deletingHistory: deletingHistory, store: store)
        }
    }

    private static func apply(_ keys: [String], deletingHistory: Bool, store: ProfileStore) {
        for key in keys {
            if deletingHistory { store.clearHistory(of: key) } else { store.hideFromContinue(key) }
        }
        NotificationCenter.default.post(name: .plexPlaybackDidEnd, object: nil)
    }
}

/// Asks whether the history goes too.
struct RemoveFromContinueDialog: ViewModifier {
    @Binding var isPresented: Bool
    let title: String
    let key: String

    @Environment(ProfileStore.self) private var store

    func body(content: Content) -> some View {
        content.alert("إزالة «\(ArabicFormat.isolated(title))» من متابعة المشاهدة؟", isPresented: $isPresented) {
            Button("إزالة فقط") { ContinueActions.remove(key, deletingHistory: false, store: store) }
            Button("إزالة وحذف السجل", role: .destructive) { ContinueActions.remove(key, deletingHistory: true, store: store) }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("«إزالة فقط» تُبقي ما شاهدته، ويرجع إذا شاهدت منه شيئًا. «حذف السجل» يرجّعه كأنك ما شاهدته.")
        }
    }
}

/// Long press on a Continue Watching poster.
struct ContinueCardMenu: ViewModifier {
    let item: PlexItem
    let client: PlexServerClient
    /// The row's titles, for «تحديد أكثر من عنوان».
    let items: [PlexItem]

    @Environment(ProfileStore.self) private var store
    @State private var asking = false
    @State private var selecting = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button(item.isEpisode ? "تحديد الحلقة كمُشاهَدة" : "تحديد كمُشاهَد", systemImage: "checkmark.circle") {
                    Task { await WatchedActions.setWatched(item, true, client: client, store: store) }
                }
                Button("إزالة من متابعة المشاهدة", systemImage: "minus.circle", role: .destructive) { asking = true }
                if items.count > 1 {
                    Button("تحديد أكثر من عنوان", systemImage: "checklist") { selecting = true }
                }
            }
            .fullScreenCover(isPresented: $selecting) {
                ContinueSelectionView(items: items, initial: item, client: client)
            }
            .modifier(RemoveFromContinueDialog(isPresented: $asking, title: item.cardTitle, key: ContinueActions.key(item)))
    }
}

