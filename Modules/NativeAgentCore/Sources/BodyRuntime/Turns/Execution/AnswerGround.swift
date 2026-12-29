import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AnswerGround.swift` | `AnswerGround`: what an answer stood on, kept on its own row in the append that writes it: each file, piece in Make, session of another agent and web page its turn looked at or changed, at the revision it had, with the call that read it and whether the body did the looking; and what the answers of a conversation still hold (`held`): the things of the last two that stood on something, and every session of another agent an earlier one stood on |

struct AnswerGround: Sendable {
    static let key = "ground"
    private static let most = 48
    private static let answers = 2

    enum Body: String, Sendable { case glanced, told }

    struct Held: Sendable {
        let answer: HistoryChatMessage
        let ground: AnswerGround
        let last: AnswerGround
        let recent: Bool
    }

    let thing: DeskThing
    let by: String
    let body: Body?
    let source: String?
    let pictureVersion: JSONValue?
    private(set) var ask: SessionStory.Ask?

    private var identity: String { ask?.key ?? thing.name }

    private init(_ thing: DeskThing, by: String, body: Body?, source: String? = nil, pictureVersion: JSONValue? = nil, ask: SessionStory.Ask? = nil) {
        self.ask = ask
        self.pictureVersion = pictureVersion
        (self.thing, self.by, self.body, self.source) = (thing, by, body, source)
    }

    private init?(_ value: JSONValue) {
        guard let thing = DeskThing(value), let by = value.objectValue?["by"]?.nonblankString else { return nil }
        let ask = SessionStory.Ask.saved(value.objectValue?["ask"])
        if value.objectValue?["ask"] != nil, ask == nil || ask?.session != thing.session { return nil }
        self.init(thing, by: by, body: value.objectValue?["body"]?.stringValue.flatMap { Body(rawValue: $0) },
                  source: value.objectValue?["source"]?.nonblankString, pictureVersion: value.objectValue?["pictureVersion"], ask: ask)
    }

    private var json: JSONValue {
        var row = thing.json.objectValue ?? [:]
        row["ask"] = ask?.json
        row["by"] = .string(by)
        row["pictureVersion"] = pictureVersion
        row["source"] = source.map(JSONValue.string)
        row["body"] = body.map { JSONValue.string($0.rawValue) }
        return .object(row)
    }

    @concurrent static func made(by turn: String, on bus: TurnTraceBus, dataRoot: URL) async -> JSONValue? {
        do {
            try await bus.flush(turnId: turn)
            var query = ExperienceStore.DetailQuery(subjects: [turn], kinds: ["tool.dispatch"], limit: 160, newestFirst: true)
            query.holding = ["$.payload.phase": try JSONValue.string("end").serialize(pretty: false)]
            var found: [(place: Int, ground: AnswerGround)] = [], seen: [String: Int] = [:]
            let lane = TurnTracePersistLane(dataRootOverride: dataRoot)
            for event in try await lane.events(query).events {
                guard let payload = event.payload.objectValue, payload["status"] == .string("ok"),
                      let by = payload["receipt"]?.objectValue?["id"]?.nonblankString else { continue }
                let about = MemoryManagerAct.witnessed(in: event.actAccount?.objectValue ?? [:])
                guard !about.isEmpty else { continue }
                let source = WorkLooks.source(payload)
                let glanced = payload["automaticOrigin"] == .string(WorkLooks.origin)
                let ask = SessionStory.Ask.saved(event.actAccount?.objectValue?["ask"])
                for (place, thing) in about.compactMap({ DeskThing($0) }).enumerated() {
                    let bound = ask?.session == thing.session ? ask : nil
                    let ground = AnswerGround(thing, by: by, body: glanced ? .glanced : nil, source: source,
                                              pictureVersion: payload["receipt"]?.objectValue?["pictureVersion"], ask: bound)
                    if let index = seen[ground.identity] {
                        if let bound, let compared = bound.compared, let latest = found[index].ground.ask,
                           latest.offset == bound.offset, latest.compared == nil {
                            found[index].ground.ask?.compared = compared
                        }
                        continue
                    }
                    if bound == nil {
                        if thing.session != nil, let action = payload["receipt"]?.objectValue?["action"]?.stringValue,
                           action == "claude.read" || action == "codex.read" { continue }
                        guard await bears(thing, dataRoot: dataRoot) else { continue }
                    }
                    seen[ground.identity] = found.count
                    found.append((place, ground))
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
        let rows = try await StandingTranscripts.saved(at: DataRootPaths.liveTranscript(session, in: dataRoot)).rows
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
                if let ask = one.ask {
                    if let earlier = ask.compared { owned.insert(ask.address + ":" + earlier) }
                    guard !owned.contains(ask.key) else { continue }
                    if one.body == .glanced, ask.compared == nil {
                        if newest[ask.key] == nil { newest[ask.key] = one }
                        continue
                    }
                    owned.insert(ask.key)
                    owned.insert(one.thing.name)
                    let last = newest[ask.key] ?? one
                    held.append(Held(answer: row, ground: one, last: last, recent: recent))
                    continue
                }
                let name = one.thing.name
                let key = one.thing.session == nil ? (one.source ?? "") + "/" + name : name
                if one.body != nil {
                    for place in [key, name] where newest[place] == nil { newest[place] = one }
                    continue
                }
                guard owned.insert(name).inserted, stood <= answers || one.thing.session != nil else { continue }
                var latest = newest[one.source == nil ? name : key]
                if latest != nil, one.pictureVersion != nil || name.hasPrefix("/") && VerifiedImageRead.imageMIME(forExtension: (name as NSString).pathExtension) != nil {
                    latest = nil
                }
                held.append(Held(answer: row, ground: one, last: latest ?? one, recent: recent))
            }
        }
        return held
    }
}
