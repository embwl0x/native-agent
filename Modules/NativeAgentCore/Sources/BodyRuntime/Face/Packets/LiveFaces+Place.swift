import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `LiveFaces+Place.swift` | A read of a place the app opens (a page, or an item on one, `Read.place`): taken through the caller's own door, whose refusal is its answer, then drawn by the page's owner (`Drawn`: its face with its levers, and its own row's words and tone; an agent's work by its job's state), and heard again when its page is published |

extension LiveFaces {
    struct Drawn: Sendable, Equatable {
        var page: String
        var item: String?
        var face: PartFace
        var line: String?
        var tone: PartFace.Tone?
        var decides: Bool
    }
}

extension LiveFaces.Read {
    static let place = PartFace.Call.place
    static let pagePrefix = "page.published:"
    static let placeSeconds = 60.0
    static let workSeconds = 15.0

    static func place(page: String?, item: String?) -> Self {
        var args: [String: JSONValue] = [:]
        args["page"] = page.map(JSONValue.string)
        args["item"] = item.map(JSONValue.string)
        return Self(action: place, args: args, on: page.map { [pagePrefix + $0] } ?? [], every: item?.hasPrefix(NativeAgentEngine.workItem) == true ? workSeconds : placeSeconds)
    }

    func answer(pages: PartFaces, dataRoot: URL, through door: @Sendable (PartFace.Call) async throws -> JSONValue) async -> LiveFaces.Outcome {
        var outcome = await LiveFaces.Outcome.reading(self, through: door)
        guard action == Self.place, outcome.error == nil, let fields = outcome.value?.objectValue,
              let page = fields["page"]?.stringValue ?? args["page"]?.stringValue else { return outcome }
        let resolved = fields["resolved"]?.stringValue
        let item: String?
        if resolved == page { item = fields["item"]?.stringValue }
        else if let resolved, resolved.hasPrefix(page + ".") || resolved.hasPrefix(page + "/") {
            item = String(resolved.dropFirst(page.count + 1))
        } else { item = fields["item"]?.stringValue ?? args["item"]?.stringValue }
        do { outcome.drawn = try await Self.drawn(page, item, pages: pages, dataRoot: dataRoot) }
        catch let error as PartCallError { return LiveFaces.Outcome(error: error.message, code: error.code) }
        catch { return LiveFaces.Outcome(error: error.localizedDescription) }
        if let drawn = outcome.drawn { outcome.value = Self.facts(drawn, text: fields["content"]) }
        return outcome
    }

    private static func drawn(_ page: String, _ item: String?, pages: PartFaces, dataRoot: URL) async throws -> LiveFaces.Drawn? {
        _ = await pages.standing(page: page)
        let shown = await pages.shown(page: page), decides = await pages.decides(page: page)
        guard let item, !item.isEmpty else { return shown.map { LiveFaces.Drawn(page: page, face: $0, line: $0.line, tone: $0.tone, decides: decides) } }
        let row = shown?.allRows.first { $0.id == item }
        let face: PartFace
        if (try? await pages.hasItem(page: page, item: item)) == true {
            face = try await pages.readItem(page: page, item: item, cursor: nil)
        } else if let row {
            face = PartFace(title: row.title, sections: [.init(id: "of", rows: [row])])
        } else if let section = shown?.sections.first(where: { $0.id == item }) {
            face = PartFace(title: section.title, sections: [section])
        } else { return nil }
        let words = [row?.value, row?.detail].compactMap { $0 }.first { !$0.isEmpty }
        return LiveFaces.Drawn(page: page, item: item, face: face, line: face.line ?? words, tone: try worked(item, dataRoot: dataRoot) ?? face.tone ?? row?.tone,
                                decides: decides)
    }

    private static func worked(_ item: String, dataRoot: URL) throws -> PartFace.Tone? {
        guard item.hasPrefix("execution:") else { return nil }
        guard let job = try AgentJobStore(dataRoot: dataRoot).jobs().first(where: { WorkOverviewRead.executionID($0) == item }) else { return nil }
        if WorkOverviewRead.needsUser(job) { return .attention }
        return !job.state.isTerminal ? .live : job.state == .failed ? .failed : .done
    }

    private static func facts(_ drawn: LiveFaces.Drawn, text: JSONValue?) -> JSONValue {
        var fields: [String: JSONValue] = ["page": .string(drawn.page), "rows": .array(drawn.face.allRows.map { row in
            var fields: [String: JSONValue] = ["title": .string(row.title)]
            fields["detail"] = row.detail.map(JSONValue.string)
            fields["value"] = row.value.map(JSONValue.string)
            fields["at"] = row.at.map(JSONValue.string)
            fields["tone"] = row.tone.map { .string($0.rawValue) }
            return .object(fields)
        })]
        fields["item"] = drawn.item.map(JSONValue.string)
        fields["title"] = drawn.face.title.map(JSONValue.string)
        fields["line"] = drawn.line.map(JSONValue.string)
        fields["tone"] = drawn.tone.map { .string($0.rawValue) }
        fields["content"] = text
        return .object(fields)
    }
}
