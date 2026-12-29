import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Subject.swift` | What a view is a view of (`of`, `Subject`): anything the app opens by its address (a page, an item on one, a job, a chat, or a name some page shows), a file on this Mac, a web address, a Make piece, or a read of a door action; the read that keeps it live, named `of` beside a face's own reads and held to the same fence, and settled on the page and item the first answer names; the id a view of it takes when none is given; and the acts of an owner's own face drawn in a view, run as that owner's page runs them only for the showing, row and call that were pressed and are still drawn there (`passed`), Trust, the Inbox and a row that answers an approval only on their own page |

extension ConversationPanes {
    struct Subject: Sendable, Equatable {
        enum Thing: Sendable, Equatable {
            case place(page: String, item: String?)
            case file(String)
            case source(String)
            case read
        }

        static let name = "of"
        static let every = 30.0
        static let teaching = "of is the address of what the view shows: a page or an item on one as app opens it (\"desk/<item>\", "
            + "\"page:today\", \"chat:<conversation id>\", \"job:<id>\", or the name a page shows), a file on this Mac (/path or ~/path), an "
            + "http(s) address, piece:<ref>, or a read {action, args?, on?, every?}."

        let given: JSONValue
        let thing: Thing
        let read: LiveFaces.Read?
    }

    static func refusedSubject(_ words: String) -> Refused {
        Refused(failure: PartCallError(code: "bad_of", message: words + " " + Subject.teaching + " Nothing was shown."), path: "args.of")
    }

    func subject(_ given: JSONValue) async throws -> Subject {
        if given.objectValue != nil {
            let read: LiveFaces.Read
            do {
                guard let declared = try LiveFaces.Read.declaration(.object([Subject.name: given]))[Subject.name] else { throw Self.refusedSubject("") }
                read = declared
            } catch let refused as Refused { throw refused }
            catch { throw Self.refusedSubject(Self.refusal(error).failure.message) }
            return Subject(given: given, thing: .read, read: read.caused ? read
                : LiveFaces.Read(action: read.action, args: read.args, on: read.on, every: Subject.every))
        }
        let words = (given.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, words.utf8.count <= PartFace.Viewport.srcLimit, !words.contains(where: \.isNewline) else {
            throw Self.refusedSubject("of is one line.")
        }
        func place(_ page: String, _ item: String?) throws -> Subject {
            let named = AppDoorNames.place(page: page, item: item ?? "")
            let item = named.item.isEmpty ? nil : named.item
            let read = LiveFaces.Read.place(page: named.page, item: item)
            guard read.call.readsPlace else { throw Self.refusedSubject("\(words) names no page to read.") }
            return Subject(given: .string(words), thing: .place(page: named.page, item: item), read: read)
        }
        let path = words.hasPrefix("file:") ? URL(string: words)?.path ?? "" : words
        if path.hasPrefix("/") || path.hasPrefix("~") {
            return Subject(given: .string(words), thing: .file(path), read: LiveFaces.Read(action: "files.info", args: ["path": .string(path)],
                                                                                          on: [LiveFaces.Read.filePrefix + path], every: nil))
        }
        if words.hasPrefix("http://") || words.hasPrefix("https://") || words.hasPrefix("piece:") {
            if case .failure(let refusal) = PartFace.Viewport.origin(words) { throw Self.refusedSubject(refusal.words) }
            return Subject(given: .string(words), thing: .source(words), read: nil)
        }
        if words.hasPrefix("job:") { return try place("desk", "execution:" + String(words.dropFirst("job:".count))) }
        if words.hasPrefix("chat:") { return try place("chat", String(words.dropFirst("chat:".count))) }
        let address = words.hasPrefix("page:") ? String(words.dropFirst("page:".count)) : words
        let parts = address.split(separator: "/", maxSplits: 1).map(String.init)
        guard let first = parts.first else { throw Self.refusedSubject("\(words) names nothing.") }
        let claims = await pages.catalog?.claims
        if words.hasPrefix("page:") || AppDoorNames.partPages.contains(AppDoorNames.resolve(first)) || claims?[first] != nil {
            return try place(first, parts.count == 2 ? parts[1] : nil)
        }
        return try place(address, nil)
    }

    static func settled(_ subject: Subject, by outcome: LiveFaces.Outcome?) -> Subject {
        guard case .place = subject.thing, let drawn = outcome?.drawn else { return subject }
        return Subject(given: .string("page:" + drawn.page + (drawn.item.map { "/" + $0 } ?? "")), thing: .place(page: drawn.page, item: drawn.item),
                       read: .place(page: drawn.page, item: drawn.item))
    }

    static func id(of given: JSONValue) -> String {
        if let said = given.stringValue, said.hasPrefix("piece:"), MakeStudio.isRef(String(said.dropFirst(6))), said != "piece:" + MakeStudio.tableRef {
            return String(said.dropFirst(6))
        }
        let words: String, whole: String
        if let fields = given.objectValue {
            words = fields["action"]?.stringValue ?? "read"
            whole = (try? given.serialize(pretty: false)) ?? words
        } else {
            whole = given.stringValue ?? ""
            words = whole.hasPrefix("/") || whole.hasPrefix("~") || whole.contains("://") ? whole.split(separator: "/").last.map(String.init) ?? "" : whole
        }
        var slug = ""
        for mark in words.lowercased().unicodeScalars {
            if ("a"..."z").contains(mark) || ("0"..."9").contains(mark) { slug.unicodeScalars.append(mark) } else if !slug.isEmpty, slug.last != "-" { slug += "-" }
        }
        if slug.first.map({ ("a"..."z").contains($0) }) != true { slug = "of-" + slug }
        if slug != whole || slug.count > 29 { slug = String(slug.prefix(22)) + "-" + String(SHA256Hex.of(Data(whole.utf8)).prefix(6)) }
        slug = slug.replacingOccurrences(of: "--", with: "-")
        return PartFaces.ownPageRefusal(slug) == nil ? slug : "of-" + slug
    }

    func passed(_ call: PartFace.Call, _ tap: PartFaces.Tap) throws -> PartFaces.Tap? {
        guard tap.door == "mac", tap.page.hasPrefix(PageFaceKey.panes), tap.row != Self.leverRow, !Self.acts.contains(call.action) else { return nil }
        guard let pane = held[tap.page], pane.showing.state.live else { throw Self.gone }
        guard tap.showing == pane.showing.id else { throw Self.replaced }
        guard let owned = pane.owned else { return nil }
        guard pane.results[Subject.name]?.error == nil, Self.offers(call, tap, in: owned) else { throw Self.gone }
        guard let drawn = pane.results[Subject.name]?.drawn, drawn.decides, !FaceFence.keepsMain(page: drawn.page, item: nil, approvals: false),
              !owned.allRows.contains(where: { $0.id == tap.row && FaceFence.keepsMain($0) }) else { return nil }
        return PartFaces.Tap(page: drawn.page, row: tap.row, action: tap.action, door: tap.door, device: tap.device, chat: tap.chat,
                             decided: tap.action != PartFace.Ask.action, renderer: tap.renderer, inHand: tap.inHand, shown: tap.shown,
                             formRevision: tap.formRevision)
    }

    private static func offers(_ call: PartFace.Call, _ tap: PartFaces.Tap, in face: PartFace) -> Bool {
        if tap.action == PartFace.Ask.action { return face.ask(at: tap.row, calling: call) != nil }
        let rows = face.allRows.filter { $0.id == tap.row }
        if tap.action == "set", rows.compactMap({ $0.control?.call }).contains(where: { call.matches($0.setting(call.args["value"] ?? .null)) }) { return true }
        if rows.flatMap({ $0.actions ?? [] }).contains(where: { $0.id == tap.action && $0.unavailable == nil && call.matches($0.call) }) { return true }
        return face.sections.compactMap(\.block).filter { $0.kind == "form" && $0.key == tap.row }.flatMap { $0.submit ?? [] }.contains { submit in
            guard submit.id == tap.action, submit.unavailable == nil, let made = submit.call else { return false }
            return made.action == call.action && made.args.allSatisfy { call.args[$0.key] == $0.value }
        }
    }
}
