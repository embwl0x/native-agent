import Dispatch
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `TurnAssembly.swift` | The resident agent reads a hypothetical opening through shared context preparation, with a call-local persona and bounded text |

enum TurnAssembly {
    static let action = "turn.assembly"
    static let tool = "turn_assembly"

    static func isAgentItself(_ turn: Turn) -> Bool {
        turn.workingHelper == nil && BotDefinition.id(forSession: ChatToolSessionInjection.currentSession(turn: turn)) == nil
    }

    static func isResident(_ turn: Turn) -> Bool {
        isAgentItself(turn) && turn.rows.threadKind?.isPeerConversation != true && turn.steeringStamp().isEmpty
    }

    static func read(_ input: [String: JSONValue], turn: Turn, callingSurface: String,
                     invocation: ChatToolInvocation) async throws -> JSONValue {
        guard isResident(turn), turn.personAct == nil, invocation.helperDoor == nil, turn.admission != nil,
              let session = ChatToolSessionInjection.currentSession(turn: turn),
              try !SessionConversation.checkedIsHelper(session, dataRoot: turn.dataRoot, includingArchived: true) else {
            return ChatToolOutcome.refusedBeforeRunning(code: "resident_turn_required",
                detail: "An opening is previewed from your own conversation with the user, in a turn nobody else steers. Nothing was read.")
        }
        let text = input["text"]?.stringValue ?? ""
        let surface = TextNormalization.trimmedLowercased(input["surface"]?.stringValue ?? "chat")
        let passages = input["without"]?.arrayValue?.compactMap(\.stringValue) ?? []
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              surface.range(of: #"\A[a-z][a-z0-9_-]{0,63}\z"#, options: .regularExpression) != nil,
              passages.count <= 64, passages.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return ChatToolOutcome.refusedBeforeRunning(code: "invalid_args",
                detail: "Pass nonblank text, a surface name, and at most 64 nonblank passages.")
        }
        let client = NativeAgentEngine.forRoot(turn.dataRoot).chatClient(profile: .mac)
        var reading = turn.with(\.resumingCheckpoint, nil)
        reading.rows.replacementUserMessageID = nil
        reading.rows.replacementAssistantMessageID = nil
        reading[PersonContinuity.self] = try TurnEngine.personContinuityAllowed(root: turn.dataRoot, sessionID: session, turn: turn)
        if surface != (turn.runtime?.surface ?? callingSurface) {
            let router = client.engine.router
            let routes = try await router.checkedRoutingSnapshotReadOnly()
            reading.admission = try router.requireAdmittedRoute(routes.routeAdmission(for: surface).modelAdmission, preview: true)
            reading.origin = nil
            reading.envelope = turn.envelope?.replacing(surface: surface)
        }
        let built = try await TurnTraceContext.$bus.withValue(.silent) {
            try await client.engine.buildTurnContextWithHistory(surface: surface, userMessage: text, sessionId: session,
                historyLimit: client.historyLimit, historyReader: client.history, personaOverride: turn.runtime?.personaID,
                startedNs: DispatchTime.now().uptimeNanoseconds, turn: reading, work: ChatTurnWork(toolInvocation: invocation))
        }
        let context = built.context
        let reach = context.turnReach
        var persona = reach.persona
        let sections = sectionSizes(persona, names: Set(context.personaDocs.keys), surface: surface)
        let removed = passages.map { remove($0, from: &persona) }
        let limit = 12_000
        return try TurnOpening(
            persona: .init(chars: persona.count, sections: sections), pins: reach.pins, facts: reach.facts,
            recall: String(reach.recall.prefix(limit)), recallTruncated: reach.recall.count > limit ? true : nil,
            packet: String(reach.packet.prefix(limit)), packetTruncated: reach.packet.count > limit ? true : nil,
            historyChars: reach.history.count, removed: removed.isEmpty ? nil : removed
        ).answer(status: "ok", ["effects": .string("none")])
    }

    private static func remove(_ passage: String, from persona: inout String) -> Bool {
        var kept = ""
        var remainder = persona.startIndex
        var start = persona.startIndex
        while let match = persona.range(of: passage, options: .literal, range: start..<persona.endIndex) {
            let startsLine = match.lowerBound == persona.startIndex || persona[persona.index(before: match.lowerBound)].isNewline
            let endsLine = match.upperBound == persona.endIndex || passage.last?.isNewline == true || persona[match.upperBound].isNewline
            if startsLine, endsLine {
                kept += persona[remainder..<match.lowerBound]
                remainder = match.upperBound
                start = match.upperBound
            } else {
                start = persona.index(after: match.lowerBound)
            }
        }
        guard remainder != persona.startIndex else { return false }
        persona = kept + persona[remainder...]
        return true
    }

    private static func sectionSizes(_ persona: String, names: Set<String>, surface: String) -> [String: Int] {
        var sizes: [String: Int] = [:]
        var section = "other"
        persona.enumerateSubstrings(in: persona.startIndex..<persona.endIndex, options: .byLines) { line, _, range, _ in
            guard let line else { return }
            if line == "Surface guidance for \(surface):" { section = "surface:\(surface)" }
            else if line.hasPrefix("# "), names.contains(String(line.dropFirst(2))) { section = String(line.dropFirst(2)) }
            sizes[section, default: 0] += persona[range].count
        }
        return sizes
    }
}

struct TurnOpening: DoorAnswer {
    let persona: Persona
    let pins: [String]
    let facts: [String]
    let recall: String
    let recallTruncated: Bool?
    let packet: String
    let packetTruncated: Bool?
    let historyChars: Int
    let removed: [Bool]?

    struct Persona: Codable, Sendable {
        let chars: Int
        let sections: [String: Int]
    }
}
