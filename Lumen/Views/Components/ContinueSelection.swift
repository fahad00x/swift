import SwiftUI

/// «تحديد أكثر من عنوان» on Continue Watching: every title of the row, removed together.
struct ContinueSelectionView: View {
    let items: [PlexItem]
    let client: PlexServerClient

    @Environment(ProfileStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String>
    @State private var asking = false

    init(items: [PlexItem], initial: PlexItem, client: PlexServerClient) {
        self.items = items
        self.client = client
        _selected = State(initialValue: [ContinueActions.key(initial)])
    }

    private var allKeys: Set<String> { Set(items.map(ContinueActions.key)) }
    /// Without titles that left the row meanwhile.
    private var chosen: Set<String> { selected.intersection(allKeys) }
    private var allSelected: Bool { chosen == allKeys }

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            HStack(spacing: 24) {
                Text(chosen.isEmpty ? "اختر العناوين" : "المحدد: \(ArabicFormat.digits(chosen.count))")
                    .font(.title3.weight(.bold))
                Spacer()
                Button(allSelected ? "إلغاء الكل" : "تحديد الكل") { selected = allSelected ? [] : allKeys }
                Button("إزالة", role: .destructive) { asking = true }
                    .disabled(chosen.isEmpty)
                Button("إلغاء") { dismiss() }
            }
            .focusSection()
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(220), spacing: 48), count: 6), spacing: 48) {
                    ForEach(items) { tile($0) }
                }
                .padding(.vertical, 30)
                .frame(maxWidth: .infinity)
            }
            .focusSection()
        }
        .padding(60)
        .background(Color.black.ignoresSafeArea())
        .alert("إزالة المحدد (\(ArabicFormat.digits(chosen.count))) من متابعة المشاهدة؟", isPresented: $asking) {
            Button("إزالة فقط") { remove(deletingHistory: false) }
            Button("إزالة وحذف السجل", role: .destructive) { remove(deletingHistory: true) }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("«إزالة فقط» تُبقي ما شاهدته، ويرجع إذا شاهدت منه شيئًا. «حذف السجل» يرجّعه كأنك ما شاهدته.")
        }
    }

    private func tile(_ item: PlexItem) -> some View {
        let key = ContinueActions.key(item)
        let on = selected.contains(key)
        return Button {
            if on { selected.remove(key) } else { selected.insert(key) }
        } label: {
            PosterCard(item: item, client: client, size: CGSize(width: 220, height: 330))
                .overlay { Color.black.opacity(on ? 0.35 : 0) }
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 44, weight: .semibold))
                        .foregroundStyle(on ? Color.orange : .white)
                        .background(Circle().fill(.black.opacity(0.5)))
                        .padding(14)
                }
        }
        .buttonStyle(.card)
        .accessibilityLabel(item.cardTitle)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func remove(deletingHistory: Bool) {
        // Closed first: it is presented by one of the cards that go away.
        let keys = Array(chosen)
        dismiss()
        ContinueActions.remove(keys, deletingHistory: deletingHistory, store: store)
    }
}
