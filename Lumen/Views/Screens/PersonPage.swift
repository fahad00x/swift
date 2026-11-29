import SwiftUI

/// An actor's (or director's) page: photo, name, birth and biography, their titles in the
/// profile's libraries, what they're known for, then everything they worked on.
struct PersonPage: View {
    let client: PlexServerClient

    @Environment(ShellState.self) private var shell: ShellState?
    @Environment(\.contentFilter) private var filter
    @State private var model: PersonPageModel
    @State private var readingBio = false
    @State private var groupID: String?
    @FocusState private var bioFocused: Bool

    init(client: PlexServerClient, route: PersonRoute) {
        self.client = client
        _model = State(initialValue: PersonPageModel(route: route, client: client))
    }

    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.07, blue: 0.08)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 30) {
                    header
                    if !model.loaded {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
                    } else {
                        work
                    }
                }
                .padding(.top, 70)
                .padding(.bottom, 100)
            }
        }
        .ignoresSafeArea()
        .onAppear { shell?.pushedPages += 1 }
        .onDisappear { shell?.pushedPages = max(0, (shell?.pushedPages ?? 1) - 1) }
        .defaultFocus($bioFocused, true)
        .task(id: filter.signature) { await model.load(filter: filter, refresh: model.loaded) }
        .fullScreenCover(isPresented: $readingBio) {
            BiographyPage(name: model.route.name, text: model.details?.summary ?? "")
        }
    }

    // MARK: Who

    private var header: some View {
        HStack(alignment: .top, spacing: 50) {
            ZStack {
                Circle().fill(Color(white: 0.2))
                Text(String(model.route.name.prefix(1)))
                    .font(.system(size: 100, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
                RemoteImage(url: client.imageURL(model.photo, width: 600, height: 600))
                    .clipShape(Circle())
            }
            .frame(width: 300, height: 300)

            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline, spacing: 24) {
                    Text(model.route.name).font(.system(size: 58, weight: .bold)).lineLimit(1)
                    if let department = model.details?.department {
                        Text(department).font(.system(size: 28)).foregroundStyle(.white.opacity(0.6))
                    }
                }
                if let facts = model.details?.facts, !facts.isEmpty {
                    HStack(alignment: .top, spacing: 60) {
                        ForEach(facts, id: \.label) { fact in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(fact.label).font(.system(size: 21, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
                                Text(fact.value).font(.system(size: 25)).lineLimit(2)
                            }
                        }
                    }
                }
                biography
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, CardKind.inset)
        .focusSection()
    }

    /// Always there (also without a biography), so the page has something in focus from the
    /// start; a click reads the whole text.
    private var biography: some View {
        let summary = model.details?.summary
        let text = summary ?? (!model.loaded ? "جارٍ التحميل…" : model.detailsFailed ? "تعذّر تحميل النبذة." : "لا توجد نبذة.")
        return Button { if summary != nil { readingBio = true } } label: {
            Text(text)
                .font(.system(size: 25))
                .foregroundStyle(.white.opacity(summary == nil ? 0.5 : 0.8))
                .lineLimit(4)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.layoutDirection, SearchText.isArabic(String(text.prefix(60))) ? .rightToLeft : .leftToRight)
                .padding(20)
        }
        .buttonStyle(PersonPanelStyle())
        .focused($bioFocused)
        .padding(.horizontal, -20)
    }

    // MARK: Work

    @ViewBuilder
    private var work: some View {
        if model.libraryFailed && model.detailsFailed {
            failure("تعذّر تحميل صفحة \(ArabicFormat.isolated(model.route.name)). تأكد من اتصالك.")
        } else if model.libraryFailed {
            failure("تعذّر تحميل الأعمال الموجودة في مكتباتك.")
        }
        if !model.library.isEmpty {
            ShelfView(shelf: Shelf(id: "person-\(model.route.cacheKey)", title: "في مكتباتك", kind: .poster,
                                   items: model.library), client: client)
        }
        if !model.knownFor.isEmpty { knownForRow }
        if !model.groups.isEmpty { filmography }
        if model.detailsFailed && !model.libraryFailed {
            failure("تعذّر تحميل النبذة وبقية الأعمال.")
        }
        if model.hasNoWork {
            ContentUnavailableView("لا توجد أعمال", systemImage: "film.stack",
                                   description: Text("ما لقينا أعمالًا في مكتباتك."))
                .frame(maxWidth: .infinity)
        }
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 20) {
            Label(message, systemImage: "wifi.exclamationmark").font(.system(size: 26)).foregroundStyle(.white.opacity(0.7))
            Button("إعادة المحاولة") { Task { await model.load(filter: filter, refresh: true) } }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .focusSection()
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 30, weight: .regular))
            .foregroundStyle(.white.opacity(0.6))
            .padding(.horizontal, CardKind.inset)
    }

    private var knownForRow: some View {
        let items = model.knownFor.compactMap(\.item)
        let context = BrowseContext(rowID: "known-\(model.route.cacheKey)", items: items.uniqued())
        return VStack(alignment: .leading, spacing: 0) {
            sectionTitle("أشهر الأعمال")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: CardKind.spacing) {
                    ForEach(model.knownFor) { credit in
                        if let item = credit.item {
                            MediaCardLink(item: item, client: client, sourceID: context.sourceID(for: item), context: context)
                        } else {
                            MissingCard(credit: credit, client: client)
                        }
                    }
                }
                .padding(.horizontal, CardKind.inset)
                .padding(.top, 34)
                .padding(.bottom, 80)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }

    private var filmography: some View {
        let group = model.groups.first { $0.id == groupID } ?? model.groups[0]
        return VStack(alignment: .leading, spacing: 24) {
            sectionTitle("كل الأعمال")
            if model.groups.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 20) {
                        ForEach(model.groups) { entry in
                            Button { groupID = entry.id } label: {
                                // verbatim: a localized string isolates both values, so nothing
                                // in it is Arabic and the count came out before the name.
                                Text(verbatim: "\(entry.title) (\(ArabicFormat.digits(entry.credits.count)))")
                            }
                                .buttonStyle(ChipButtonStyle(isSelected: entry.id == group.id))
                        }
                    }
                    .padding(.horizontal, CardKind.inset)
                    .padding(.vertical, 12)
                }
                .scrollClipDisabled()
                .focusSection()
            }
            LazyVStack(spacing: 10) {
                ForEach(group.credits) { credit in
                    if let item = credit.item {
                        NavigationLink(value: DetailRoute(item: item, sourceID: "credit-\(credit.id)")) {
                            CreditLine(credit: credit, client: client)
                        }
                        .buttonStyle(PersonPanelStyle())
                    } else {
                        // Focusable, so the list scrolls through it; nothing to open.
                        Button {} label: { CreditLine(credit: credit, client: client) }
                            .buttonStyle(PersonPanelStyle())
                    }
                }
            }
            .padding(.horizontal, CardKind.inset - 20)
            .focusSection()
        }
    }
}

/// The whole biography; its paragraphs take focus so the remote scrolls through them.
private struct BiographyPage: View {
    let name: String
    let text: String

    var body: some View {
        ZStack {
            Color.black
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(name).font(.system(size: 48, weight: .bold)).padding(.horizontal, 20).padding(.bottom, 20)
                    ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                        Button {} label: {
                            Text(paragraph)
                                .font(.system(size: 29))
                                .lineSpacing(8)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .environment(\.layoutDirection,
                                             SearchText.isArabic(String(paragraph.prefix(60))) ? .rightToLeft : .leftToRight)
                                .padding(20)
                        }
                        .buttonStyle(PersonPanelStyle())
                    }
                }
                .frame(width: 1300)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 90)
            }
        }
        .ignoresSafeArea()
    }

    private var paragraphs: [String] {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

/// A title that isn't in the libraries: dimmed, nothing to open.
private struct MissingCard: View {
    let credit: PersonCredit
    let client: PlexServerClient

    var body: some View {
        Button {} label: {
            ZStack {
                Color(white: 0.13)
                Image(systemName: credit.isShow ? "tv" : "film").font(.system(size: 44)).foregroundStyle(.white.opacity(0.2))
                RemoteImage(url: client.imageURL(credit.thumb, width: ArtworkSize.posterWidth, height: ArtworkSize.posterHeight))
                    .opacity(0.45)
            }
            .frame(width: CardKind.poster.size.width, height: CardKind.poster.size.height)
            .overlay(alignment: .bottom) {
                Text("ليس في مكتباتك")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Color.black.opacity(0.7))
            }
            .clipShape(RoundedRectangle(cornerRadius: CardKind.cornerRadius, style: .continuous))
        }
        .buttonStyle(.card)
        .accessibilityLabel("\(credit.title)، ليس في مكتباتك")
    }
}

/// «كل الأعمال»: poster, title, character, year.
private struct CreditLine: View {
    let credit: PersonCredit
    let client: PlexServerClient

    var body: some View {
        let available = credit.item != nil
        HStack(spacing: 28) {
            ZStack {
                Color(white: 0.13)
                Image(systemName: credit.isShow ? "tv" : "film").foregroundStyle(.white.opacity(0.2))
                RemoteImage(url: client.imageURL(credit.item?.posterPath ?? credit.thumb, width: 160, height: 240))
            }
            .frame(width: 72, height: 108)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .compositingGroup()
            .opacity(available ? 1 : 0.5)
            VStack(alignment: .leading, spacing: 6) {
                Text(credit.item?.title ?? credit.title)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white.opacity(available ? 1 : 0.6))
                    .lineLimit(1)
                if let role = credit.role {
                    Text(ArabicFormat.isolated(role)).font(.system(size: 23)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }
            }
            Spacer(minLength: 20)
            Text(available ? "في مكتباتك" : "ليس في مكتباتك")
                .font(.system(size: 22, weight: available ? .semibold : .regular))
                .foregroundStyle(available ? ArtworkStatusOverlay.orange : Color.white.opacity(0.4))
            Text(credit.subtitle)
                .font(.system(size: 23))
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: 220, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

/// Focus: a faint panel behind the row or text.
private struct PersonPanelStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { StyleBody(configuration: configuration) }

    private struct StyleBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .background {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color.white.opacity(isFocused ? 0.16 : 0))
                }
                .animation(.easeOut(duration: 0.15), value: isFocused)
        }
    }
}
