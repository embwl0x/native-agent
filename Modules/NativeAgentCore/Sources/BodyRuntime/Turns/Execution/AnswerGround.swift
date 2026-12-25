import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AnswerGround.swift` | `AnswerGround`: what an answer stood on, kept on its own row in the append that writes it: each file, piece in Make, session of another agent and web page its turn looked at or changed, at the revision it had, with the call that read it and whether the body did the looking or only told of it; and what the answers of a conversation still hold (`held`): the things of the last two that stood on something, and every session of another agent an earlier one stood on |

struct AnswerGround: Sendable {
    static let key = "ground"
    private static let toldKind = "mind.ground_told"
    private static let most = 48
    private static let answers = 2

    enum Body: String, Sendable { case glanced, told }

    struct Held: Sendable {
        let answer: HistoryChatMessage
        let ground: AnswerGround
        let last: AnswerGround
        let near: Bool
        let recent: Bool
    }

    let thing: DeskThing
    let by: String
    let body: Body?
    let source: String?

    private init(_ thing: DeskThing, by: String, body: Body?, source: String? = nil) {
        (self.thing, self.by, self.body, self.source) = (thing, by, body, source)
    }

    private init?(_ value: JSONValue) {
        guard let thing = DeskThing(value), let by = value.objectValue?["by"]?.nonblankString else { return nil }
        self.init(thing, by: by, body: value.objectValue?["body"]?.stringValue.flatMap { Body(rawValue: $0) },
                  source: value.objectValue?["source"]?.nonblankString)
    }

    private var json: JSONValue {
        var row = thing.json.objectValue ?? [:]
        row["by"] = .string(by)
        row["source"] = source.map(JSONValue.string)
        row["body"] = body.map { JSONValue.string($0.rawValue) }
        return .object(row)
    }

    static func tell(_ moved: [AnswerGround], ended: [String: Date], surface: String, turn: Turn) {
        let told = moved.compactMap { one -> JSONValue? in
            guard let session = one.thing.session, let at = ended[session] else { return nil }
            return AnswerGround(.session(session, read: at), by: one.by, body: .told, source: one.source).json
        }
        guard !told.isEmpty else { return }
        TurnTraceBus.fireFromContext(kind: toldKind, sessionId: turn.session, surface: surface, payload: .object([key: .array(told)]), turn: turn)
    }

    @concurrent static func made(by turn: String, on bus: TurnTraceBus, dataRoot: URL) async -> JSONValue? {
        do {
            try await bus.flush(turnId: turn)
            var query = ExperienceStore.DetailQuery(subjects: [turn], kinds: ["tool.dispatch"], limit: 160, newestFirst: true)
            query.holding = ["$.payload.phase": try JSONValue.string("end").serialize(pretty: false)]
            var found: [(place: Int, ground: AnswerGround)] = [], seen: Set<String> = []
            let lane = TurnTracePersistLane(dataRootOverride: dataRoot)
            for event in try await lane.events(query).events {
                guard let payload = event.payload.objectValue, payload["status"] == .string("ok"),
                      let by = payload["receipt"]?.objectValue?["id"]?.nonblankString else { continue }
                let about = MemoryManagerAct.witnessed(in: event.actAccount?.objectValue ?? [:])
                guard !about.isEmpty else { continue }
                let source = WorkLooks.source(payload)
                let glanced = payload["automaticOrigin"] == .string(WorkLooks.origin)
                for (place, thing) in about.compactMap({ DeskThing($0) }).enumerated() where !seen.contains(thing.name) {
                    guard await bears(thing, dataRoot: dataRoot) else { continue }
                    seen.insert(thing.name)
                    found.append((place, AnswerGround(thing, by: by, body: glanced ? .glanced : nil, source: source)))
                }
            }
            for event in try await lane.events(.init(subjects: [turn], kinds: [toldKind], limit: 1, newestFirst: true)).events {
                for told in (event.payload.objectValue?[key]?.arrayValue ?? []).compactMap({ AnswerGround($0) }) where seen.insert(told.thing.name).inserted {
                    found.append((0, told))
                }
            }
            guard !found.isEmpty else { return nil }
            let ordered = found.enumerated().sorted { ($0.element.place, $0.offset) < ($1.element.place, $1.offset) }
            return .array(ordered.prefix(most).map(\.element.ground.json))
        } catch {
            if !(error is CancellationError) { nativeLog("[ground] what an answer stood on could not be kept: %@", error.localizedDescription) }
            return nil
        }
    }

    private static func bears(_ thing: DeskThing, dataRoot: URL) async -> Bool {
        if let session = thing.session { return await Presences.at(dataRoot).stand(of: session) != nil }
        if thing.isWebPage || DeskThing.madeRef(thing.name) != nil { return true }
        guard thing.name.hasPrefix("/") else { return false }
        return thing.absent || thing.revision != nil
            && (try? URL(fileURLWithPath: thing.name).resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true
    }

    static func held(in session: String, before turn: Turn? = nil, dataRoot: URL) async throws -> [Held] {
        let rows = try await StandingTranscripts.saved(at: SessionHistoryReader.liveTranscript(session, in: dataRoot)).rows
        let redone = [turn?.rows.replacementUserMessageID, turn?.rows.replacementAssistantMessageID].compactMap { $0 }
        let end = redone.isEmpty ? rows.endIndex : rows.firstIndex { row in row.savedMessageID.map(redone.contains) == true } ?? rows.endIndex
        var newest: [String: AnswerGround] = [:], owned: Set<String> = [], held: [Held] = [], stood = 0
        var recent = true
        for row in rows[..<end].reversed() {
            guard row.role == "assistant", !row.isCard, row.facts["mechanicalKind"] == nil,
                  turn == nil || row.facts["turnTraceId"]?.stringValue != turn?.id else { continue }
            defer { recent = false }
            guard row.facts["untrusted_sources"]?.arrayValue?.isEmpty != false,
                  let kept = row.facts[key]?.arrayValue?.compactMap({ AnswerGround($0) }) else { continue }
            if kept.contains(where: { $0.body == nil }) { stood += 1 }
            for one in kept {
                let name = one.thing.name
                let key = one.thing.session == nil ? (one.source ?? "") + "/" + name : name
                if one.body != nil {
                    for place in [key, name] where newest[place] == nil { newest[place] = one }
                    continue
                }
                guard owned.insert(name).inserted, stood <= answers || one.thing.session != nil else { continue }
                let latest = newest[one.source == nil ? name : key]
                held.append(Held(answer: row, ground: one, last: latest ?? one, near: stood <= answers, recent: recent))
            }
        }
        return held
    }
}
