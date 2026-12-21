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
        guard let context = built?.context else {
            throw ToolFailureError("The opening did not finish preparing its context.", effects: .none)
        }
        let reach = context.turnReach
        var persona = reach.persona
        let sections = sectionSizes(persona, names: Set(context.personaDocs.keys), surface: surface)
        let changes: [JSONValue] = passages.enumerated().map { index, passage in
            let removed = remove(passage, from: &persona)
            return .object(["index": .int(Int64(index)), "found": .bool(removed), "removed": .bool(removed)])
        }
        let limit = 12_000
        return .object(["status": .string("ok"), "effects": .string("none"),
            "persona": .object(["chars": .int(Int64(persona.count)),
                "sections": .object(sections)]),
            "pins": .array(reach.pins.map(JSONValue.string)), "facts": .array(reach.facts.map(JSONValue.string)),
            "recall": .string(String(reach.recall.prefix(limit))), "recall_truncated": .bool(reach.recall.count > limit),
            "packet": .string(String(reach.packet.prefix(limit))), "packet_truncated": .bool(reach.packet.count > limit),
            "history_chars": .int(Int64(reach.history.count)), "without": .array(changes),
        ])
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

    private static func sectionSizes(_ persona: String, names: Set<String>, surface: String) -> [String: JSONValue] {
        var sizes: [String: Int64] = [:]
        var section = "other"
        persona.enumerateSubstrings(in: persona.startIndex..<persona.endIndex, options: .byLines) { line, _, range, _ in
            guard let line else { return }
            if line == "Surface guidance for \(surface):" { section = "surface:\(surface)" }
            else if line.hasPrefix("# "), names.contains(String(line.dropFirst(2))) { section = String(line.dropFirst(2)) }
            sizes[section, default: 0] += Int64(persona[range].count)
        }
        return sizes.mapValues(JSONValue.int)
    }
}
