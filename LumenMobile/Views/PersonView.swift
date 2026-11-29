import SwiftUI

/// An actor's (or director's) page: photo, name, birth and biography, their titles in the
/// profile's libraries, what they're known for, then everything they worked on.
struct PersonView: View {
    let client: PlexServerClient

    @Environment(ProfileStore.self) private var store
    @Environment(\.contentFilter) private var filter
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var model: PersonPageModel
    @State private var bioExpanded = false
    @State private var groupID: String?
    /// Credits shown of the chosen group (some have hundreds).
    @State private var shown = PersonView.page

    private static let page = 30

    init(client: PlexServerClient, route: PersonRoute) {
        self.client = client
        _model = State(initialValue: PersonPageModel(route: route, client: client))
    }

    private var metrics: Metrics { Metrics(sizeClass) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                biography
                if !model.loaded {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                } else {
                    if model.libraryFailed && model.detailsFailed {
                        failure("تعذّر تحميل صفحة \(ArabicFormat.isolated(model.route.name)). تأكد من اتصالك.")
                    } else if model.libraryFailed {
                        failure("تعذّر تحميل الأعمال الموجودة في مكتباتك.")
                    }
                    if !model.library.isEmpty {
                        ShelfRow(title: "في مكتباتك", items: model.library.mergingCopies(store), client: client)
                    }
                    if !model.knownFor.isEmpty { knownForRow }
                    if !model.groups.isEmpty { filmography }
                    if model.detailsFailed && !model.libraryFailed {
                        failure("تعذّر تحميل النبذة وبقية الأعمال.")
                    }
                    if model.hasNoWork {
                        ContentUnavailableView("لا توجد أعمال", systemImage: "film.stack",
                                               description: Text("ما لقينا أعمالًا في مكتباتك."))
                    }
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 40)
        }
        .navigationBarTitleDisplayMode(.inline)
        .task(id: filter.signature) { await model.load(filter: filter, refresh: model.loaded) }
    }

    // MARK: Who

    private var header: some View {
        let size: CGFloat = metrics.isWide ? 190 : 120
        return HStack(alignment: .center, spacing: metrics.isWide ? 28 : 18) {
            ZStack {
                Circle().fill(Color.white.opacity(0.1))
                Text(String(model.route.name.prefix(1)))
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
                RemoteImage(url: client.imageURL(model.photo, width: 600, height: 600))
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(model.route.name)
                    .font(metrics.isWide ? .largeTitle.weight(.bold) : .title2.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                if let department = model.details?.department {
                    Text(department).font(.subheadline).foregroundStyle(Theme.accent)
                }
                ForEach(model.details?.facts ?? [], id: \.label) { fact in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(fact.label).font(.caption2).foregroundStyle(.secondary)
                        Text(fact.value).font(.footnote)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, metrics.margin)
    }

    /// The biography comes in English or Arabic: laid out in its own direction.
    @ViewBuilder
    private var biography: some View {
        if let summary = model.details?.summary {
            let arabic = SearchText.isArabic(String(summary.prefix(60)))
            VStack(alignment: .leading, spacing: 8) {
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(bioExpanded ? nil : 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, arabic ? .rightToLeft : .leftToRight)
                if summary.count > 260 {
                    Button(bioExpanded ? "عرض أقل" : "عرض المزيد") { withAnimation { bioExpanded.toggle() } }
                        .font(.footnote.weight(.semibold))
                        .tint(Theme.accent)
                }
            }
            .frame(maxWidth: metrics.isWide ? 900 : .infinity, alignment: .leading)
            .padding(.horizontal, metrics.margin)
        }
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 12) {
            Label(message, systemImage: "wifi.exclamationmark")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("إعادة المحاولة") { Task { await model.load(filter: filter, refresh: true) } }
                .buttonStyle(.bordered)
                .tint(Theme.accent)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, metrics.margin)
        .padding(.vertical, 8)
    }

    // MARK: Work

    private var knownForRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("أشهر الأعمال").padding(.horizontal, metrics.margin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: metrics.isWide ? 18 : 12) {
                    ForEach(model.knownFor) { credit in
                        if let item = credit.item {
                            DetailLink(item: item) { PosterCard(item: item, client: client, width: metrics.posterWidth) }
                                .buttonStyle(.plain)
                                .itemContextMenu(item, client: client)
                        } else {
                            MissingPoster(credit: credit, client: client, width: metrics.posterWidth)
                        }
                    }
                }
                .padding(.horizontal, metrics.margin)
            }
        }
    }

    private var filmography: some View {
        let group = model.groups.first { $0.id == groupID } ?? model.groups[0]
        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle("كل الأعمال").padding(.horizontal, metrics.margin)
            if model.groups.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.groups) { entry in
                            let selected = entry.id == group.id
                            Button {
                                groupID = entry.id
                                shown = Self.page
                            } label: {
                                Text(verbatim: "\(entry.title) (\(ArabicFormat.digits(entry.credits.count)))")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(selected ? Color.black : Color.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(Capsule().fill(selected ? Color.white : Color.white.opacity(0.14)))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, metrics.margin)
                }
            }
            LazyVStack(spacing: 0) {
                ForEach(group.credits.prefix(shown)) { credit in
                    if let item = credit.item {
                        DetailLink(item: item) { CreditRow(credit: credit, client: client) }
                            .buttonStyle(.plain)
                    } else {
                        CreditRow(credit: credit, client: client)
                    }
                    Divider().overlay(Color.white.opacity(0.1))
                }
                if group.credits.count > shown {
                    Button("عرض المزيد") { shown += Self.page }
                        .font(.subheadline.weight(.semibold))
                        .tint(Theme.accent)
                        .frame(maxWidth: .infinity, minHeight: 52)
                }
            }
            .frame(maxWidth: metrics.isWide ? 820 : .infinity)
            .padding(.horizontal, metrics.margin)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(metrics.isWide ? .title2.weight(.bold) : .title3.weight(.bold))
    }
}

/// A title that isn't in the libraries: dimmed, nothing to open.
private struct MissingPoster: View {
    let credit: PersonCredit
    let client: PlexServerClient
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color(white: 0.13)
                Image(systemName: credit.isShow ? "tv" : "film").font(.title).foregroundStyle(.white.opacity(0.2))
                RemoteImage(url: client.imageURL(credit.thumb, width: ArtworkSize.posterWidth, height: ArtworkSize.posterHeight))
            }
            .frame(width: width, height: width * 1.5)
            .compositingGroup()
            .opacity(0.5)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(credit.title).font(.caption.weight(.semibold)).lineLimit(1).foregroundStyle(.white.opacity(0.7))
            Text("ليس في مكتباتك").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: width)
        .accessibilityElement(children: .combine)
    }
}

/// «كل الأعمال»: poster, title, character, year; a title of the libraries opens.
private struct CreditRow: View {
    let credit: PersonCredit
    let client: PlexServerClient

    var body: some View {
        let available = credit.item != nil
        HStack(spacing: 14) {
            ZStack {
                Color(white: 0.13)
                Image(systemName: credit.isShow ? "tv" : "film").foregroundStyle(.white.opacity(0.2))
                RemoteImage(url: client.imageURL(credit.item?.posterPath ?? credit.thumb, width: 160, height: 240))
            }
            .frame(width: 52, height: 78)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .compositingGroup()
            .opacity(available ? 1 : 0.5)
            VStack(alignment: .leading, spacing: 4) {
                Text(credit.item?.title ?? credit.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(available ? Color.white : Color.white.opacity(0.6))
                    .lineLimit(2)
                if let role = credit.role {
                    Text(ArabicFormat.isolated(role)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(credit.subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if available {
                Text("في مكتباتك").font(.caption2.weight(.semibold)).foregroundStyle(Theme.accent)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
