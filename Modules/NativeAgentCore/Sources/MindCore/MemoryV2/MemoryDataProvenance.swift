import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MemoryDataProvenance.swift` | `MemoryWriteContext` builds roots from tellings, attested tellers and whose words the turn had read; `MemoryDataProvenance` reads steering and presents each root as a `MemoryRootLine` |

public struct MemoryWriteContext: Sendable {
    public let turn: Turn?
    public let senseReads: SenseTurnReads?
    public let telling: MemoryRoot.Telling?
    public let lifecycle: String?
    let material: [String]?
    private let tellers: [String]?
    private let recordedUser: Bool
    var correctionReview: CorrectionReview?
    let writtenAt: Date

    public init(turn: Turn?, senseReads: SenseTurnReads?, telling: MemoryRoot.Telling?, lifecycle: String? = nil) {
        self.init(turn: turn, senseReads: senseReads, telling: telling, lifecycle: lifecycle, tellers: nil)
    }

    package init(turn: Turn?, senseReads: SenseTurnReads?, telling: MemoryRoot.Telling?, lifecycle: String? = nil, tellers: [String]?,
                 recordedUser: Bool = false) {
        self.turn = turn
        self.senseReads = senseReads
        self.telling = telling
        self.lifecycle = lifecycle
        self.material = nil
        self.tellers = tellers
        self.recordedUser = recordedUser
        self.writtenAt = Date()
    }

    public init(material: [String], telling: MemoryRoot.Telling, lifecycle: String? = nil) {
        self.turn = nil
        self.senseReads = nil
        self.telling = telling
        self.lifecycle = lifecycle
        self.material = material
        self.tellers = nil
        self.recordedUser = false
        self.writtenAt = Date()
    }

    public var through: [String] { material ?? MemoryDataProvenance.through(turn: turn) }

    var turnSteers: Bool { material == nil }

    private var read: [String] { turn?.wordsRead?.before ?? [] }

    public func root(dataRoot: URL) throws -> MemoryRoot {
        guard let telling else {
            throw ToolFailureError("""
                These words state no way they came to be known, so nothing was written; a root is never guessed.
                """, effects: .none, owner: "memory store", code: "memory_telling_missing", status: .failed,
                instruction: "The writer states how the words came to be known before saving them.")
        }
        return rooting(telling, dataRoot: dataRoot)
    }

    public func rooting(_ telling: MemoryRoot.Telling, dataRoot: URL) -> MemoryRoot {
        if recordedUser, telling == self.telling, telling.how == .told, telling.quoted {
            return MemoryDataProvenance.root(telling, through: [], from: [], turnSteers: false, at: writtenAt, dataRoot: dataRoot)
        }
        let through = self.through
        if telling.how == .told, let teller = telling.by, tellers?.contains(teller) == true, through.contains(teller) {
            return attestedRoot(teller, through: through, trust: PeerDataTaint.readTrust(dataRoot, through))
        }
        return MemoryDataProvenance.root(telling, through: through, from: telling.quoted ? [] : read, turnSteers: material == nil, at: writtenAt, dataRoot: dataRoot)
    }

    public func restatesOwnPast(dataRoot: URL) -> Bool {
        guard let telling else { return false }
        let root = rooting(telling, dataRoot: dataRoot)
        return root.how == .remembered || root.at != NativeTimestampFormat.fractionalZulu(writtenAt)
    }

    func stamping(_ metadata: JSONValue?, dataRoot: URL) throws -> JSONValue? {
        let roots: [MemoryRoot]
        if let tellers {
            let through = self.through
            guard !tellers.isEmpty, tellers.allSatisfy({ through.contains($0) }) else {
                throw ToolFailureError("Every teller must be attested by this ask.", effects: .none,
                    code: "memory_teller_steered", status: .refused)
            }
            let trust = PeerDataTaint.readTrust(dataRoot, through)
            roots = tellers.map { attestedRoot($0, through: through, trust: trust) }
        } else {
            roots = [try root(dataRoot: dataRoot)]
        }
        return MemoryRoot.setting(roots, in: try MemorySenseProvenance.stamping(metadata, reads: senseReads))
    }

    private func attestedRoot(_ teller: String, through: [String], trust: PeerDataTaint.TrustRead) -> MemoryRoot {
        let stamp = NativeTimestampFormat.fractionalZulu(writtenAt)
        return MemoryRoot(how: .told, by: MemoryDataProvenance.attestedTellerName(teller, trust: trust), at: stamp,
                          written: stamp, through: through, teller: teller, from: read)
    }
}

public struct MemoryRootLine: Codable, Sendable {
    public let line: String
    public let how: String?
    public let by: String?
    public let at: String?
    public let steered: Bool
    public let person: Bool?
}

public enum MemoryDataProvenance {
    public typealias TrustRead = PeerDataTaint.TrustRead
    public static let unreadableRoots = "unreadable memory roots"

    public static var calendar: Calendar { MemoryRoot.calendar(in: .current) }

    public static func presentation(_ text: String, metadata: JSONValue?, trust: PeerDataTaint.TrustRead) -> String {
        MemoryDisplayText.attributed(text, sources: displayedSources(in: metadata, trust: trust))
    }

    private static func displayedSources(in metadata: JSONValue?, trust: PeerDataTaint.TrustRead) -> [String] {
        guard case .held(let roots) = MemoryRoot.reading(metadata) else {
            return steering([unreadableRoots], trust: trust)
        }
        return displayed(steering(recorded(in: roots), trust: trust), rootsHeld: true)
    }

    public static func displayed(_ principals: [String], rootsHeld: Bool) -> [String] {
        rootsHeld ? principals.map { $0 == unreadableRoots ? "an unnamed source" : $0 } : principals
    }

    public static func reading(dataRoot: URL, _ metadata: [JSONValue?], principals: [String] = []) -> PeerDataTaint.TrustRead {
        PeerDataTaint.readTrust(dataRoot, metadata.flatMap { recorded(in: $0) } + principals)
    }

    public static func through(turn: Turn?) -> [String] {
        guard let turn, turn.peerSteering != nil || turn.origin != nil || turn.envelope != nil else { return [] }
        var sources = turn.peerSteering?.checkpointSources ?? []
        if turn.envelope?.surface == "agent-bridge" {
            let peer = turn.envelope?.verifiedUserId.map { "peer:" + $0 } ?? "another agent"
            if !sources.contains(peer) { sources.append(peer) }
        }
        return sources
    }

    public static func steering(_ principals: [String], trust: PeerDataTaint.TrustRead) -> [String] {
        return principals.filter { !trust.ownerTrusts(trust.principal($0)) }
    }

    public static func steering(_ principals: [String], dataRoot: URL) -> [String] {
        steering(principals, trust: PeerDataTaint.readTrust(dataRoot, principals))
    }

    static func recorded(in metadata: JSONValue?) -> [String] {
        guard case .held(let roots) = MemoryRoot.reading(metadata) else { return [unreadableRoots] }
        return recorded(in: roots)
    }

    static func recorded(in roots: [MemoryRoot]) -> [String] {
        let retold = roots.filter { $0.toldByPerson }.map(\.written).max()
        var principals: [String] = []
        for root in roots {
            for principal in root.through where !principals.contains(principal) {
                if principal == unreadableRoots, let retold, retold > root.written { continue }
                principals.append(principal)
            }
        }
        return principals
    }

    public static func sources(in metadata: JSONValue?, trust: PeerDataTaint.TrustRead) -> [String] {
        steering(recorded(in: metadata), trust: trust)
    }

    static func sources(in metadata: JSONValue?, dataRoot: URL) -> [String] {
        steering(recorded(in: metadata), dataRoot: dataRoot)
    }

    public static func steers(_ root: MemoryRoot, trust: PeerDataTaint.TrustRead) -> Bool { !steering(root.through, trust: trust).isEmpty }

    public static func fields(in metadata: JSONValue?, trust: PeerDataTaint.TrustRead) -> [String: JSONValue] {
        fields(steeredBy: displayedSources(in: metadata, trust: trust))
    }

    public static func fields(steeredBy sources: [String]) -> [String: JSONValue] {
        guard !sources.isEmpty else { return ["peer_sources": .array([])] }
        return ["untrusted_remote_data": .bool(true), "peer_sources": .array(sources.map(JSONValue.string)),
                "agent": .string(sources.joined(separator: ", ")), "source_boundary": .bool(true)]
    }

    static func root(_ telling: MemoryRoot.Telling, through: [String], from: [String], turnSteers: Bool, at written: Date, dataRoot: URL) -> MemoryRoot {
        if telling.teller == nil, turnSteers, let teller = steering(through, dataRoot: dataRoot).first {
            return told(by: teller, through: through, from: from, at: written, dataRoot: dataRoot)
        }
        let teller = telling.teller == CognitiveCare.ownerKey && through.isEmpty ? nil : telling.teller
        let at = NativeTimestampFormat.fractionalZulu(telling.since ?? written)
        return MemoryRoot(how: telling.how, by: telling.by.flatMap(MemoryRoot.validName), at: at,
                          written: NativeTimestampFormat.fractionalZulu(written), through: through, teller: teller, from: from)
    }

    public static func presented(_ root: MemoryRoot, trust: PeerDataTaint.TrustRead) -> MemoryRoot {
        if let teller = root.teller {
            let name = attestedTellerName(teller, trust: trust) ?? root.by
            return MemoryRoot(how: .told, by: name, at: root.at, written: root.written, through: root.through, teller: teller, from: root.from)
        }
        if let teller = steering(root.through, trust: trust).first(where: { !material.contains($0) }) {
            return MemoryRoot(how: .told, by: tellerName(teller, trust: trust), at: root.at, written: root.written, through: root.through, teller: nil, from: root.from)
        }
        if root.how == .told, root.by == nil, let peer = root.through.first(where: { $0.hasPrefix("peer:") }),
           let name = trust.sourceName(peer).flatMap(MemoryRoot.validName) {
            return MemoryRoot(how: .told, by: name, at: root.at, written: root.written, through: root.through, teller: nil, from: root.from)
        }
        return root
    }

    package static func attestedTellerName(_ teller: String, trust: PeerDataTaint.TrustRead) -> String? {
        guard teller.hasPrefix("peer:") else { return nil }
        return trust.doorName(String(teller.dropFirst(5))).flatMap(MemoryRoot.validName)
    }

    static let material: Set<String> = ["unattributed dream material", "untrusted stored content", unreadableRoots]

    static func tellerName(_ principal: String, trust: PeerDataTaint.TrustRead) -> String {
        let contact = trust.sourceName(principal) ?? trust.sourceName(trust.principal(principal))
        return contact.flatMap(MemoryRoot.validName) ?? "an agent I don't trust"
    }

    static func told(by principal: String, through: [String], from: [String], at written: Date, dataRoot: URL) -> MemoryRoot {
        let name = PeerDataTaint.sourceName(dataRoot, principal) ?? principal
        let stamp = NativeTimestampFormat.fractionalZulu(written)
        return MemoryRoot(how: .told, by: MemoryRoot.validName(name), at: stamp, written: stamp, through: through, teller: nil, from: from)
    }

    public static let unnamedPerson = "the user"

    public static func toldByPerson(dataRoot: URL) -> MemoryRoot.Telling {
        do {
            guard let name = try MemoryRecallQueryExpansion.names(storeDirectory: dataRoot.appendingPathComponent("memory")).user else {
                nativeLog("Memory root: the user's name is not recorded in the memory profile; the root attributes the telling to the user")
                return MemoryRoot.Telling(how: .told, by: unnamedPerson, quoted: true)
            }
            guard let valid = MemoryRoot.validName(name) else {
                nativeLog("Memory root: the user's recorded name is not a root name; the root attributes the telling to the user")
                return MemoryRoot.Telling(how: .told, by: unnamedPerson, quoted: true)
            }
            return MemoryRoot.Telling(how: .told, by: valid, quoted: true)
        } catch {
            nativeLog("Memory root: the memory profile could not be read (%@); the root attributes the telling to the user", error.localizedDescription)
            return MemoryRoot.Telling(how: .told, by: unnamedPerson, quoted: true)
        }
    }

    public static func firstKnown(_ metadata: JSONValue?, trust: PeerDataTaint.TrustRead) -> String? {
        guard case .held(let roots) = MemoryRoot.reading(metadata) else { return nil }
        return MemoryRoot.firstKnown(roots.map { presented($0, trust: trust) })?.at
    }

    public static func rootLines(_ metadata: JSONValue?, calendar: Calendar = MemoryDataProvenance.calendar,
                                 trust: PeerDataTaint.TrustRead) -> [MemoryRootLine] {
        switch MemoryRoot.reading(metadata) {
        case .held(let roots):
            return MemoryRoot.ordered(roots).map { root in
                let shown = presented(root, trust: trust)
                return MemoryRootLine(line: shown.line(calendar: calendar), how: shown.how.rawValue, by: shown.by, at: shown.at,
                                      steered: steers(root, trust: trust), person: root.toldByPerson)
            }
        case .unreadable(let reason):
            return [MemoryRootLine(line: "Where this came from can't be read: \(reason)", how: nil, by: nil, at: nil, steered: true, person: nil)]
        }
    }

    public static func rootsJSON(_ metadata: JSONValue?, calendar: Calendar = MemoryDataProvenance.calendar,
                                 trust: PeerDataTaint.TrustRead) -> JSONValue {
        .array(rootLines(metadata, calendar: calendar, trust: trust).map { root in
            var row: [String: JSONValue] = ["line": .string(root.line), "how": root.how.map(JSONValue.string) ?? .null,
                "by": root.by.map(JSONValue.string) ?? .null, "at": root.at.map(JSONValue.string) ?? .null, "steered": .bool(root.steered)]
            row["person"] = root.person.map(JSONValue.bool)
            return .object(row)
        })
    }

    public static func lead(_ metadata: JSONValue?, calendar: Calendar = MemoryDataProvenance.calendar,
                            trust: PeerDataTaint.TrustRead) -> String {
        switch MemoryRoot.reading(metadata) {
        case .held(let roots): return MemoryRoot.lead(of: roots.map { presented($0, trust: trust) }, calendar: calendar) ?? ""
        case .unreadable(let reason): return "where this came from can't be read: \(reason)"
        }
    }

    static func author(surface: String, peer: Bool) -> String {
        surface == "studio_wander" ? "app" : peer ? "peer" : "user"
    }

    public static func sourceMetadata(sessionId: String?, messageId: String?, turnId: String?, at: Date,
                                      speaker: String, words: String?) -> [String: JSONValue] {
        var evidence: [String: JSONValue] = ["speaker": .string(speaker)]
        if let sessionId { evidence["session_id"] = .string(sessionId) }
        if let messageId { evidence["message_id"] = .string(messageId) }
        if let turnId { evidence["turn_id"] = .string(turnId) }
        let words = MemoryTextClip.wordClip((words ?? "").trimmingCharacters(in: .whitespacesAndNewlines), cap: 400)
        if !words.isEmpty { evidence["words"] = .string(words) }
        return ["evidence": .object(evidence), "observed_at": .string(at.ISO8601Format()),
                "valid_from": .string(at.ISO8601Format())]
    }

    public static func turnMetadata(turnId: String?, origin: AfterTurnOrigin?) -> [String: JSONValue] {
        var meta: [String: JSONValue] = [:]
        if let turnId { meta["turn_id"] = .string(turnId) }
        guard let origin else { return meta }
        meta["session_id"] = .string(origin.sessionId)
        if let runId = origin.runId { meta["run_id"] = .string(runId) }
        meta["history"] = .string("history:" + origin.messageId)
        meta["turn_at"] = .string((origin.occurredAt ?? Date()).ISO8601Format())
        return meta
    }

    public static func dayKey(_ instant: Date, calendar: Calendar = .current) -> String {
        NativeTimestampFormat.calendarDay(instant, calendar: calendar)
    }
}
