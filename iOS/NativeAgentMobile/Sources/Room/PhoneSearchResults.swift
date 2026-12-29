import NativeAgentShared
import SwiftUI
// Blueprint: | `PhoneSearchResults.swift` | What a search in the drawer found, on this phone and with no signal: things and the table's rows, what was said and the conversations, the agent's pages and what stands on them; looked for off the main thread, with the last finds standing until the next are here |

struct PhoneSearchResults: View {
    private struct Row: Identifiable {
        let id: String
        let title: String
        let detail: String?
        let place: PhoneReach.Place
    }

    private struct Place: Equatable, Sendable {
        let id: String
        let title: String
        let detail: String?
    }

    private struct Wish: Equatable, Sendable {
        let words: String
        let recent: [PhoneRecent]
        let talks: [ChatSession]
        let faces: [String: PartFaceSnapshot]
    }

    private struct OnPage: Sendable {
        let page: String
        let home: String?
        let row: PartFace.Row
    }

    private struct Matches: Sendable {
        var things: [PhoneRecent] = []
        var talks: [ChatSession] = []
        var places: Set<String> = []
        var table: [OnPage] = []
        var agent: [OnPage] = []
    }

    private struct Found {
        var things: [PhoneRecent] = []
        var table: [Row] = []
        var talks: [ChatSession] = []
        var agent: [Row] = []
        var ready = false

        var isEmpty: Bool { things.isEmpty && table.isEmpty && talks.isEmpty && agent.isEmpty }
    }

    private struct Search: Equatable {
        let words: String
        let zone: String?
        var before: ZoneStore.SearchPlace?
    }

    let words: String
    let recent: [PhoneRecent]
    @Environment(PairedMacClient.self) private var client
    @State private var found = Found()
    @State private var page = ShelfPage()
    @State private var requested: Search?
    @State private var finished: Search?
    @State private var failure: String?
    private let sync = iCloudSyncEngine.shared

    var body: some View {
        let wish = Wish(words: words, recent: recent, talks: ConversationShelf.shared.conversations, faces: sync.faces.snapshots)
        let first = Search(words: words, zone: PhoneHand.shared.hold?.zone)
        let search = requested.flatMap { $0.words == words && $0.zone == first.zone ? $0 : nil } ?? first
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xl) {
            results(search)
        }
        .task(id: wish) { await look(for: wish) }
        .task(id: search) { await read(search) }
    }

    @ViewBuilder private func results(_ search: Search) -> some View {
        if !found.things.isEmpty || !found.table.isEmpty {
            section("Things") {
                if !found.things.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: NativeAgentSpacing.md) { ForEach(found.things) { PhoneRecentTile(recent: $0) } }
                    }
                    .scrollClipDisabled()
                }
                ForEach(found.table) { line($0) }
            }
        }
        if !found.talks.isEmpty || !page.hits.isEmpty {
            section("Conversations") {
                ForEach(found.talks) { session in
                    Button { PhoneConversations.choose(session.id, client: client) } label: {
                        PhoneDrawerLine(title: session.displayTitle, symbol: "bubble.left")
                    }
                    .buttonStyle(.plain)
                }
                if !page.hits.isEmpty {
                    let titles = Dictionary(ConversationShelf.shared.sessions.map { ($0.id, $0.displayTitle) }, uniquingKeysWith: { first, _ in first })
                    ForEach(page.hits) { hit in
                        PhoneOpens(PhoneThing(.hit(hit))) {
                            PhoneSearchLine(hit: hit, title: titles[hit.line.conversation]?.trimmedNonEmpty)
                        }
                    }
                }
                if finished == search, let next = page.next, failure == nil {
                    Button("Show older matches") { requested = Search(words: words, zone: search.zone, before: next) }
                        .frame(minHeight: 44)
                }
            }
        }
        if !found.agent.isEmpty {
            section(sync.displayName(fallback: "Agent")) { ForEach(found.agent) { line($0) } }
        }
        if finished != search {
            ProgressView("Searching this \(PhoneDevice.name)")
        } else if let failure {
            Text(failure).font(.callout)
        } else if page.incomplete {
            Text("I couldn’t read every message on this \(PhoneDevice.name). Some matches may be missing.").font(.callout)
        } else if found.ready, found.isEmpty, page.hits.isEmpty {
            Text("Nothing on this \(PhoneDevice.name) matches “\(words)”.").font(.callout).foregroundStyle(AlivePalette.secondary)
        }
    }

    private func read(_ search: Search) async {
        if search.before == nil {
            requested = nil
            if search.zone != finished?.zone { page = ShelfPage() }
        }
        finished = nil
        failure = nil
        do {
            let more = try await ConversationShelf.shared.search(search.words, before: search.before)
            guard !Task.isCancelled else { return }
            if search.before == nil { page = ShelfPage() }
            var known = Set(page.hits.map(\.id))
            page.hits += more.hits.filter { known.insert($0.id).inserted }
            page.next = more.next
            page.incomplete = page.incomplete || more.incomplete
        } catch {
            guard !Task.isCancelled else { return }
            if search.before == nil { page = ShelfPage() }
            failure = "I couldn’t finish searching this \(PhoneDevice.name). " + error.localizedDescription
        }
        finished = search
    }

    private func look(for wish: Wish) async {
        found.ready = false
        let places = AgentPage.places
        let matches = await Self.matches(wish, places: places.map { Place(id: $0.id, title: $0.title, detail: $0.detail) })
        guard !Task.isCancelled else { return }
        found = Found(things: matches.things, table: matches.table.map(row), talks: matches.talks,
                      agent: places.filter { matches.places.contains($0.id) }.map { Row(id: "place:" + $0.id, title: $0.title, detail: $0.detail, place: .thing($0.thing)) }
                          + matches.agent.map(row),
                      ready: true)
    }

    @concurrent nonisolated private static func matches(_ wish: Wish, places: [Place]) async -> Matches {
        guard let query = FindWords(wish.words) else { return Matches() }
        func matches(_ text: String?) -> Bool { text.flatMap { query.first(in: $0) } != nil }
        func rows(on pages: [String]) -> [OnPage] {
            pages.flatMap { page -> [OnPage] in
                guard !Task.isCancelled, let face = wish.faces[page]?.drawnFace else { return [] }
                let home = QuietToolPage.page(named: page)?.title ?? face.title
                return face.allRows.lazy.filter { matches($0.title) || matches($0.detail) }.prefix(6).map { OnPage(page: page, home: home, row: $0) }
            }
        }
        return Matches(things: Array(wish.recent.lazy.filter { matches($0.thing.title) }.prefix(12)),
                       talks: Array(wish.talks.lazy.filter { $0.archived != true && matches($0.displayTitle) }.prefix(8)),
                       places: Set(places.filter { matches($0.title) || matches($0.detail) }.map(\.id)),
                       table: rows(on: ["desk"]), agent: rows(on: wish.faces.keys.filter { $0 != "desk" }.sorted()))
    }

    private func row(_ match: OnPage) -> Row {
        let place = match.row.open.map { PhoneReach.place($0) } ?? .thing(PhoneThing(.page(.row(page: match.page, row: match.row.id))))
        return Row(id: match.page + "/" + match.row.id, title: match.row.title, detail: match.row.detail.trimmedNonEmpty ?? match.home, place: place)
    }

    @ViewBuilder private func line(_ row: Row) -> some View {
        let label = PhoneDrawerLine(title: row.title, detail: row.detail)
        switch row.place {
        case .onMac(let reason): PhoneDrawerLine(title: row.title, detail: reason)
        case .thing(let thing): PhoneOpens(thing) { label }
        default: Button { _ = PhoneRoom.shared.follow(row.place) } label: { label }.buttonStyle(.plain)
        }
    }

    private func section(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(AlivePalette.secondary).accessibilityAddTraits(.isHeader)
            rows()
        }
    }
}
