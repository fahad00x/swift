import SwiftUI

/// «تحديد أكثر من عنوان» on Continue Watching: every title of the row, removed together.
struct ContinueSelectionView: View {
    let items: [PlexItem]
    let client: PlexServerClient
    @State private var selected: Set<String>

    @Environment(ProfileStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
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
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Metrics(sizeClass).isWide ? 140 : 100), spacing: 12)], spacing: 12) {
                    ForEach(items) { tile($0) }
                }
                .padding(16)
            }
            .navigationTitle(chosen.isEmpty ? "اختر العناوين" : "المحدد: \(ArabicFormat.digits(chosen.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button(allSelected ? "إلغاء الكل" : "تحديد الكل") { selected = allSelected ? [] : allKeys }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button(role: .destructive) { asking = true } label: {
                    Text("إزالة من متابعة المشاهدة").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(chosen.isEmpty)
                .padding(16)
                .background(.bar)
            }
        }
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
            ZStack {
                Color(white: 0.13)
                Image(systemName: "tv").font(.title).foregroundStyle(.white.opacity(0.2))
                RemoteImage(url: client.posterURL(item))
                Color.black.opacity(on ? 0.35 : 0)
            }
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(on ? .black : .white, on ? Theme.accent : .white)
                    .background(Circle().fill(.black.opacity(0.4)))
                    .padding(8)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.accent, lineWidth: on ? 3 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.cardTitle)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func remove(deletingHistory: Bool) {
        ContinueActions.remove(Array(chosen), deletingHistory: deletingHistory, store: store)
        dismiss()
    }
}
