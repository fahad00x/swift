import Foundation
import Observation

// An actor's (or director's) page, the same data on every device. In Plex's order: who they are,
// their titles in the libraries, what they're known for, then everything they worked on, newest
// first. The libraries come from the server; the rest from plex.tv (Discover), which needs the
// title matched by Plex's own agent and no TMDB key.

/// Opens a person's page (navigation value).
struct PersonRoute: Hashable {
    let name: String
    let thumb: String?
    /// The server's number; nil for a title read from the on-device library (names only).
    let tagID: String?
    /// plex.tv's id; nil for people of other agents (no details, only library titles).
    let tagKey: String?

    init(_ tag: PlexTag) {
        name = tag.tag
        thumb = tag.thumb
        tagID = tag.tagID
        tagKey = tag.tagKey
    }

    var cacheKey: String { tagKey ?? tagID ?? name }
}

/// Who they are, from plex.tv.
struct PersonDetails {
    var thumb: String?
    var summary: String?
    var bornAt: String?
    var diedAt: String?
    var birthPlace: String?
    /// "Acting", "Directing"…
    var knownFor: String?

    /// «تمثيل»
    var department: String? {
        guard let knownFor, !knownFor.isEmpty else { return nil }
        let names = ["acting": "تمثيل", "directing": "إخراج", "writing": "كتابة", "production": "إنتاج",
                     "sound": "صوت", "camera": "تصوير", "editing": "مونتاج", "art": "تصميم",
                     "costume & make-up": "أزياء ومكياج", "visual effects": "مؤثرات بصرية",
                     "creator": "تأليف", "crew": "طاقم العمل"]
        return names[knownFor.lowercased()]
    }

    /// «تاريخ الميلاد», «تاريخ الوفاة», «مكان الميلاد»: only those known.
    var facts: [(label: String, value: String)] {
        var out: [(String, String)] = []
        if let born = ArabicFormat.date(plex: bornAt) {
            out.append(("تاريخ الميلاد", born + (diedAt == nil ? ageText(until: nil) : "")))
        }
        if let died = ArabicFormat.date(plex: diedAt) { out.append(("تاريخ الوفاة", died + ageText(until: diedAt))) }
        if let birthPlace, !birthPlace.isEmpty { out.append(("مكان الميلاد", ArabicFormat.isolated(birthPlace))) }
        return out
    }

    /// « (٧٥ سنة)», empty without full dates.
    private func ageText(until end: String?) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        func day(_ text: String?) -> Date? {
            let parts = (text ?? "").prefix(10).split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        }
        guard let from = day(bornAt), let to = end == nil ? Date() : day(end),
              let years = calendar.dateComponents([.year], from: from, to: to).year, (1...130).contains(years) else { return "" }
        let word: String
        switch years {
        case 1: return " (سنة واحدة)"
        case 2: return " (سنتان)"
        case 3...10: word = "سنوات"
        default: word = "سنة"
        }
        return " (\(ArabicFormat.digits(years)) \(word))"
    }
}

/// A title they worked on, as plex.tv lists it.
struct PersonCredit: Identifiable {
    let id: String
    let type: String
    let title: String
    let year: Int?
    let date: String?
    let thumb: String?
    let role: String?
    /// The copy in the profile's libraries; nil: not there (shown, but can't be opened).
    var item: PlexItem?

    var isShow: Bool { type == "show" }
    var guid: String { "plex://\(type)/\(id)" }

    /// «مسلسل • ٢٠٢٤»
    var subtitle: String {
        ArabicFormat.joined([isShow ? "مسلسل" : "فيلم", year.map { ArabicFormat.digits($0) } ?? ""])
    }
}

/// «تمثيل», «إخراج»… with their titles, newest first.
struct PersonCreditGroup: Identifiable {
    let id: String
    let title: String
    var credits: [PersonCredit]
}

@MainActor
@Observable
final class PersonPageModel {
    let route: PersonRoute
    private let client: PlexServerClient

    private(set) var details: PersonDetails?
    /// Titles in the profile's libraries, newest first.
    private(set) var library: [PlexItem] = []
    private(set) var knownFor: [PersonCredit] = []
    private(set) var groups: [PersonCreditGroup] = []
    /// The first answers (or failures) arrived.
    private(set) var loaded = false
    /// The server couldn't be reached.
    private(set) var libraryFailed = false
    /// plex.tv couldn't be reached.
    private(set) var detailsFailed = false
    private var loading = false

    init(route: PersonRoute, client: PlexServerClient) {
        self.route = route
        self.client = client
    }

    var photo: String? { details?.thumb ?? route.thumb }

    /// Nothing of theirs to show at all (not an error).
    var hasNoWork: Bool {
        loaded && library.isEmpty && knownFor.isEmpty && groups.isEmpty && !libraryFailed && !detailsFailed
    }

    /// - Parameter refresh: ask again even if it was loaded (the profile's filter changed, a retry).
    func load(filter: ContentFilter, refresh: Bool = false) async {
        guard !loading, refresh || !loaded || libraryFailed || detailsFailed else { return }
        loading = true
        defer { loading = false }
        async let titles = fetchLibrary()
        async let remote = PersonDiscover.shared.person(route, client: client)
        let (found, person) = await (titles, remote)
        guard !Task.isCancelled else { return }

        // Titles plex.tv credits them with that this server lists without them in its cast.
        let guids = Set((person.known + person.groups.flatMap(\.credits)).map(\.guid))
        let local = guids.isEmpty ? [] : await LocalLibrary.shared.allItems(server: client.machineIdentifier)
        let matched = await Task.detached { [userState = client.userState] in
            local.filter { $0.guid.map(guids.contains) == true }.map { $0.applying(userState) }
        }.value
        let allowed = await filter.resolve((found.items + matched).uniqued(), client: client)
        guard !Task.isCancelled else { return }

        let index = LibraryMatch(allowed)
        let inCast = Set(found.items.map(\.ratingKey))
        library = allowed.filter { inCast.contains($0.ratingKey) }
            .sorted { ($0.originallyAvailableAt ?? "\($0.year ?? 0)") > ($1.originallyAvailableAt ?? "\($1.year ?? 0)") }
        details = person.details ?? details
        // A kids profile sees only titles of its own libraries: nothing says what the others are rated.
        let kids = filter.isKids
        func resolved(_ credits: [PersonCredit]) -> [PersonCredit] {
            let out = credits.map { credit in
                var credit = credit
                credit.item = index.item(for: credit)
                return credit
            }
            return kids ? out.filter { $0.item != nil } : out
        }
        knownFor = resolved(person.known)
        groups = person.groups.compactMap { group in
            let credits = resolved(group.credits)
            return credits.isEmpty ? nil : PersonCreditGroup(id: group.id, title: group.title, credits: credits)
        }
        libraryFailed = found.failed
        detailsFailed = person.failed
        loaded = true
    }

    /// The server's answer, else what it answered last time, else the titles on the device that
    /// name them.
    private func fetchLibrary() async -> (items: [PlexItem], failed: Bool) {
        let name = route.name
        func works(_ items: [PlexItem]) -> [PlexItem] {
            items.filter { $0.type == "movie" || $0.type == "show" }.uniqued()
        }
        var failed = false
        if let id = route.tagID ?? route.tagKey {
            do {
                return (works(try await client.personMedia(id)), false)
            } catch PlexError.http(404) {
                // The server forgot this number (its cast was refreshed): by name below.
            } catch {
                failed = true
                if let saved = try? await PlexResponseCache.$policy.withValue(.cacheOnly, operation: {
                    try await client.personMedia(id)
                }) { return (works(saved), false) }
            }
        }
        let local = await LocalLibrary.shared.allItems(server: client.machineIdentifier)
        let named = await Task.detached { [userState = client.userState] in
            local.filter { item in (item.roles + item.directors).contains { $0.tag == name } }
                .map { $0.applying(userState) }
        }.value
        return (works(named), failed && named.isEmpty)
    }
}

/// Finds the library copy of a plex.tv title: the same guid, else (titles of other agents) the
/// same kind, name and year.
private struct LibraryMatch {
    private var byGuid: [String: PlexItem] = [:]
    private var byName: [String: PlexItem] = [:]

    init(_ items: [PlexItem]) {
        for item in items {
            if let guid = item.guid, guid.hasPrefix("plex://") {
                if byGuid[guid] == nil { byGuid[guid] = item }
            }
            for title in Set([item.title, item.originalTitle].compactMap { $0 }) {
                if let key = Self.key(item.type, title, item.year), byName[key] == nil { byName[key] = item }
            }
        }
    }

    func item(for credit: PersonCredit) -> PlexItem? {
        byGuid[credit.guid] ?? Self.key(credit.type, credit.title, credit.year).flatMap { byName[$0] }
    }

    private static func key(_ type: String, _ title: String, _ year: Int?) -> String? {
        guard let year else { return nil }
        // «Dracula (2020)»: the year some servers add to the name.
        let name = SearchText.normalize(title.replacingOccurrences(of: #"\s*\(\d{4}\)$"#, with: "", options: .regularExpression))
        return name.isEmpty ? nil : "\(type)|\(name)|\(year)"
    }
}

/// People from plex.tv, kept for the session (going back and forth between pages is instant).
actor PersonDiscover {
    static let shared = PersonDiscover()

    struct Person {
        var details: PersonDetails?
        var known: [PersonCredit] = []
        var groups: [PersonCreditGroup] = []
        /// Something couldn't be fetched (a person plex.tv doesn't have is not a failure).
        var failed = false
    }

    private var cache: [String: Person] = [:]

    func person(_ route: PersonRoute, client: PlexServerClient) async -> Person {
        guard let key = route.tagKey else { return Person() }
        if let cached = cache[key] { return cached }
        async let about = Self.fetch(client, key, "")
        async let known = Self.fetch(client, key, "/person_known_for")
        async let credits = Self.fetch(client, key, "/credits")
        let (a, k, c) = await (about, known, credits)
        var person = Person()
        person.failed = a.failed || k.failed || c.failed
        person.details = a.data.flatMap(Self.details)
        person.known = k.data.map(Self.knownFor) ?? []
        person.groups = c.data.map(Self.groups) ?? []
        if !person.failed {
            if cache.count > 60 { cache.removeAll() }
            cache[key] = person
        }
        return person
    }

    /// A refusal (no such person, a managed account without filmographies) means «nothing to
    /// show»; no connection or a server error is a failure worth retrying.
    private static func fetch(_ client: PlexServerClient, _ key: String, _ part: String) async -> (data: Data?, failed: Bool) {
        do {
            return (try await client.discoverPerson(key, part), false)
        } catch PlexError.http(let code) where code < 500 && code != 429 {
            return (nil, false)
        } catch PlexError.unauthorized {
            return (nil, false)
        } catch {
            return (nil, true)
        }
    }

    // MARK: Parsing

    private static func container(_ data: Data) -> [String: Any] {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["MediaContainer"] as? [String: Any] ?? [:]
    }

    private static func text(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    private static func details(_ data: Data) -> PersonDetails? {
        guard let person = (container(data)["Metadata"] as? [[String: Any]])?.first else { return nil }
        return PersonDetails(thumb: text(person["thumb"]), summary: text(person["summary"]), bornAt: text(person["bornAt"]),
                             diedAt: text(person["diedAt"]), birthPlace: text(person["birthPlace"]),
                             knownFor: text(person["knownFor"]))
    }

    private static func credit(_ title: [String: Any], role: String?) -> PersonCredit? {
        guard let id = text(title["ratingKey"]), let name = text(title["title"]),
              let type = text(title["type"]), type == "movie" || type == "show" else { return nil }
        return PersonCredit(id: id, type: type, title: name, year: title["year"] as? Int,
                            date: text(title["originallyAvailableAt"]), thumb: text(title["thumb"]), role: role)
    }

    private static func knownFor(_ data: Data) -> [PersonCredit] {
        var seen = Set<String>()
        return (container(data)["Metadata"] as? [[String: Any]] ?? [])
            // «parentTitle» is the character here.
            .compactMap { credit($0, role: text($0["parentTitle"])) }
            .filter { seen.insert($0.id).inserted }
    }

    private static func groups(_ data: Data) -> [PersonCreditGroup] {
        let names = ["actor": "تمثيل", "appeared": "ظهور", "director": "إخراج", "writer": "كتابة", "producer": "إنتاج",
                     "music": "موسيقى", "camera": "تصوير", "editor": "مونتاج", "creator": "تأليف", "other": "أعمال أخرى"]
        return (container(data)["CreditGroup"] as? [[String: Any]] ?? []).compactMap { group in
            guard let type = text(group["type"]) else { return nil }
            var seen = Set<String>()
            let credits = (group["Credit"] as? [[String: Any]] ?? []).compactMap { entry -> PersonCredit? in
                guard let title = entry["Metadata"] as? [String: Any] else { return nil }
                return credit(title, role: text(entry["role"]))
            }
            .filter { seen.insert($0.id).inserted }
            .sorted { ($0.date ?? "\($0.year ?? 0)") > ($1.date ?? "\($1.year ?? 0)") }
            guard !credits.isEmpty else { return nil }
            return PersonCreditGroup(id: type, title: names[type] ?? text(group["title"]) ?? type, credits: credits)
        }
    }
}
