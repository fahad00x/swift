import Foundation
import TVServices

/// «متابعة المشاهدة» on the Apple TV's Home screen, from what the app last wrote.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        guard let shelf = ShelfSnapshot.read(), let folder = ShelfSnapshot.folder, !shelf.items.isEmpty else { return nil }
        let items = shelf.items.compactMap { entry -> TVTopShelfSectionedItem? in
            guard let link = ShelfSnapshot.link(entry.ratingKey, profile: shelf.profileID) else { return nil }
            let item = TVTopShelfSectionedItem(identifier: entry.ratingKey)
            item.title = entry.title
            item.imageShape = .poster
            item.playbackProgress = entry.progress ?? 0
            let image = folder.appendingPathComponent(entry.image)
            item.setImageURL(image, for: .screenScale1x)
            item.setImageURL(image, for: .screenScale2x)
            item.displayAction = TVTopShelfAction(url: link)
            item.playAction = TVTopShelfAction(url: link)
            return item
        }
        let section = TVTopShelfItemCollection(items: items)
        section.title = "متابعة المشاهدة"
        return TVTopShelfSectionedContent(sections: [section])
    }
}
