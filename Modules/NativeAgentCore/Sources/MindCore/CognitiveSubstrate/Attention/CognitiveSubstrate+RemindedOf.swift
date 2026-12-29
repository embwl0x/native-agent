import Foundation
import NativeAgentCore

// Blueprint: | `CognitiveSubstrate+RemindedOf.swift` | The prepared history supplies Sound and care reminders in one read. Both signs of a care share an exchange and repeat key |

package enum CognitiveHistoryRead: TurnPart {
    package typealias Match = (care: UUID, source: String, pointer: String, atom: ContextAtomID, at: Date, positive: Bool, detail: String, rank: Double)
    package typealias Result = (matches: [Match], unavailable: [String])
    package typealias Reader = @Sendable ([CognitiveCare], Date?) async -> (reminders: Result, sound: CognitiveSubstrate.Sound?)
    package static let unset: Reader? = nil
}

extension CognitiveSubstrate {
    static let remindedOfMinTurns = 6
    static let remindedOfValenceFloor = 0.35
    static let remindedOfRepeatWindow: TimeInterval = 24 * 60 * 60
    static let reminderPrefix = "- I recall "
    static let reminderLineCharacters = 144

    package struct Reminder: Sendable, Equatable {
        let id: String
        let line: String
        let care: UUID
        let rank: Double
        package let pointer: String
        package let atoms: [ContextAtomID]
    }

    func reminder(among matches: [CognitiveHistoryRead.Match], outside frame: Set<String>,
                  at now: Date, since state: CognitiveCapsulePresentationState) -> Reminder? {
        guard !matches.isEmpty, Self.remindedOfCadenceAllows(capsulePresentationState) else { return nil }
        for lead in matches where lead.at <= now && !frame.contains(lead.source) {
            let id = lead.care.uuidString + "@" + lead.source
            guard id.utf8.count <= CognitiveCapsulePresentationState.remindedOfKeyBytes else { continue }
            let last = [state.remindedOfSurfaced[id], capsulePresentationState.remindedOfSurfaced[id]].compactMap { $0 }.max()
            if let last, now.timeIntervalSince(last) < Self.remindedOfRepeatWindow { continue }
            let pointer = " [\(lead.pointer)]"
            let room = Self.reminderLineCharacters - Self.reminderPrefix.count - pointer.count
            guard room >= 8 else { continue }
            let detail = capsuleSignalText(lead.detail, maxCharacters: CognitiveCare.noteCharacters)
            guard isUsefulCapsuleSignalText(detail) else { continue }
            var text = Self.reminderExcerpt(detail, room: room)
            var atoms = [lead.atom]
            let available = room - 7
            if available >= 16, let opposite = matches.first(where: {
                $0.care == lead.care && $0.source == lead.source && $0.positive != lead.positive && $0.at <= now
            }) {
                let other = capsuleSignalText(opposite.detail, maxCharacters: CognitiveCare.noteCharacters)
                if isUsefulCapsuleSignalText(other) {
                    let first = min(detail.count, max(available / 2, available - other.count))
                    let left = Self.reminderExcerpt(detail, room: first)
                    let right = Self.reminderExcerpt(other, room: available - left.count)
                    text = lead.positive ? "+ \(left) / − \(right)" : "− \(left) / + \(right)"
                    atoms.append(opposite.atom)
                }
            }
            let age = ContextMemoryLead.ageTag(recordedAt: lead.at, now: now, calendar: .current)
            if text.count + 1 + age.count <= room { text += " " + age }
            return Reminder(id: id, line: Self.reminderPrefix + text + pointer, care: lead.care,
                            rank: lead.rank, pointer: lead.pointer, atoms: atoms)
        }
        return nil
    }

    private static func reminderExcerpt(_ text: String, room: Int) -> String {
        text.count <= room ? text : MemoryTextClip.wordClip(text, cap: room - 1) + "…"
    }

    static func remindedOfCadenceAllows(_ state: CognitiveCapsulePresentationState) -> Bool {
        guard state.remindedOfLastSurfacedAt != nil else { return true }
        return state.remindedOfTurnsSinceSurfaced >= remindedOfMinTurns
    }

    static func boundRemindedOfLedger(_ ledger: inout [String: Date]) {
        let cap = CognitiveCapsulePresentationState.remindedOfLedgerCapacity
        guard ledger.count > cap else { return }
        let victims = ledger
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value < rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(ledger.count - cap)
            .map(\.key)
        for victim in victims { ledger.removeValue(forKey: victim) }
    }

    func historyCues(
        for request: CognitiveCapsuleRequest,
        from read: CognitiveFrozenRead,
        among reachable: [CognitiveCare],
        felt: inout (signals: FeltSignals, fingerprint: FeltLineRender?)?,
        unreadable: inout [String],
        turn: Turn
    ) async -> (matches: [CognitiveHistoryRead.Match], sound: Sound?) {
        guard let reader = turn[CognitiveHistoryRead.self],
              !request.userMessage.allSatisfy(\.isWhitespace),
              request.mode == .inject, request.resolvedTurnKind == .live else { return ([], nil) }
        let cosines: [UUID: Double] = read.configuration.replyAssociations ? await reminderCosines(
            for: request, from: read, among: reachable, felt: &felt, unreadable: &unreadable, turn: turn) : [:]
        let touched: [CognitiveCare] = cosines.isEmpty ? [] : Self.caresStandingOut(cosines, among: reachable).map(\.care)
        let soundAt = read.configuration.replyFeelings && request.fromUser ? read.fixedAt : nil
        guard !touched.isEmpty || soundAt != nil else { return ([], nil) }
        let reading = await reader(touched, soundAt)
        unreadable += reading.reminders.unavailable
        let matches = reading.reminders.matches.sorted { lhs, rhs in
            if lhs.care != rhs.care {
                let left = cosines[lhs.care] ?? 0, right = cosines[rhs.care] ?? 0
                return left != right ? left > right : lhs.care.uuidString < rhs.care.uuidString
            }
            return lhs.rank != rhs.rank ? lhs.rank > rhs.rank : lhs.atom < rhs.atom
        }
        return (matches, reading.sound)
    }

    private func reminderCosines(
        for request: CognitiveCapsuleRequest,
        from read: CognitiveFrozenRead,
        among reachable: [CognitiveCare],
        felt: inout (signals: FeltSignals, fingerprint: FeltLineRender?)?,
        unreadable: inout [String],
        turn: Turn
    ) async -> [UUID: Double] {
        guard Self.remindedOfCadenceAllows(read.capsulePresentationState) else { return [:] }

        let query: String
        if read.configuration.replyFeelings {
            let items = read.workspace.items.filter { capsuleEligibleWorkspaceNode($0.node) }
            guard let signals = feltSignalsForCapsule(
                from: items,
                request: request,
                frozenRead: read) else { return [:] }
            let fingerprint = feltFingerprintLine(
                signals: signals,
                workspaceItems: items,
                reachable: reachable,
                request: request,
                from: read,
                turn: turn)
            felt = (signals, fingerprint)
            guard let fingerprint else { return [:] }
            guard fingerprint.carriedObject
                    || abs(signals.valence) >= Self.remindedOfValenceFloor else { return [:] }
            guard Self.feltFamilySign(fingerprint.family) != 0 else { return [:] }
            query = fingerprint.text
        } else {
            query = request.userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        do {
            return try await careCosines(to: query, among: reachable, turn: turn) ?? [:]
        } catch {
            unreadable.append("recalled care meaning (" + error.localizedDescription + ")")
            careMeaningUnread(error)
            return [:]
        }
    }
}
