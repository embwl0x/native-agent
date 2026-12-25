import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacFourVerbs+Outcome.swift` | `MacFourVerbsReply.came`, `Movement`, `answering`: what a Mac act came to, made in one place from what stands after it: `MacWindowThing` before the act against after it, the file a save wrote, up to three short texts that read differently now (a field's only when its label is known to name no secret), else what its own check saw, and never how the app's reply went; done when any of it was seen, not known when nothing was or when its own check could not prove it (`isUnproven`), whatever else in the window changed, which is told beside it, not done when it was refused or the thing asked for is not there; the sentence is the reply's first line and `came` in its detail, and a reply that made none says its own first line |

extension MacFourVerbs {
    final class Movement: Sendable {
        private struct State {
            var spare: Int
            var change: MacControlChange?
            var asBefore = false
            var press: SettledPress?
            var steps = 0
            var undeclared = false
            var first: Sighting?
            var last: Sighting?
        }
        private let state: Mutex<State>

        init(spare: Int) { state = Mutex(State(spare: spare)) }

        var change: MacControlChange? { state.withLock { $0.change } }
        var asBefore: Bool { state.withLock { $0.asBefore } }
        func did(_ reply: MacFourVerbsReply) -> Bool {
            state.withLock { $0.steps > 0 ? !$0.undeclared : $0.asBefore || MacFourVerbs.didAsDeclared(reply) }
        }
        var spare: Int { state.withLock { $0.spare } }
        func saw(_ before: Sighting?, _ after: Sighting?) {
            state.withLock {
                $0.first = $0.first ?? before
                $0.last = after
            }
        }
        func reads(context: MacOperationContext) -> [String] {
            let seen = state.withLock { ($0.first, $0.last) }
            guard let first = seen.0, let last = seen.1, let was = first.percept, !was.truncated, let now = last.percept,
                  let window = first.window?.nativeWindow, window == last.window?.nativeWindow else { return [] }
            let frame = MacLookFrame.from(percept: was, frameId: first.frameId, capturedAt: Date(), windowTitle: was.windowTitle,
                caps: MacPerceptionCompiler.comparisonCaps(for: was))
            let diff = MacActClosedLoop.diff(before: frame, after: now, afterWindowTitle: now.windowTitle,
                afterCaps: MacPerceptionCompiler.comparisonCaps(for: now), beforeCoversModals: first.coversModals,
                afterCoversModals: last.coversModals, beforeSheetless: nil, afterSheetless: nil, pressedPath: nil)
            let rows = diff.readoutsChanged.map { (path: $0.path, role: $0.role, text: $0.afterText, json: $0.afterJSON) }
                + diff.readoutsAdded.map { (path: $0.path, role: $0.role, text: $0.text, json: $0.textJSON) }
            let short = rows.filter { row in
                guard !MacActClosedLoop.positionRoles.contains(row.role), let text = row.text, text.count <= 40,
                      !text.contains(where: \.isNewline) else { return false }
                guard MacActClosedLoop.canType(role: row.role) else { return true }
                guard let field = last.nativeTargets[row.path] else { return false }
                return MacAXExecutionLane.sync {
                    MacAXAttributeRead.labelNamesNoSecret(field.identity.element, role: field.role, frame: field.frame, context: context)
                }
            }.sorted { MacPerceptionCompiler.pathIsBefore($0.path, $1.path) }
                .compactMap { MacPerceptionCompiler.displayText($0.text, json: $0.json) }
            return short.count <= 3 ? short : []
        }

        func pressing() {
            state.withLock {
                $0.change = nil
                $0.asBefore = false
                $0.press = nil
            }
        }
        func hold(_ press: SettledPress) { state.withLock { $0.press = press } }
        func takePress() -> SettledPress? {
            state.withLock { state in
                defer { state.press = nil }
                return state.press
            }
        }
        func spend() { state.withLock { $0.spare -= 1 } }
        func learned(_ change: MacControlChange, asBefore: Bool) {
            state.withLock {
                $0.change = change
                $0.asBefore = asBefore
            }
        }
        func step(_ reply: MacFourVerbsReply) {
            state.withLock {
                $0.steps += 1
                if !$0.asBefore, !MacFourVerbs.didAsDeclared(reply) { $0.undeclared = true }
                $0.asBefore = false
            }
        }
    }

    static func didAsDeclared(_ reply: MacFourVerbsReply) -> Bool {
        reply.detail["verification"] == .string(MotorVerificationState.satisfied.rawValue)
            && [nil, MacActClosedLoop.ActClassification.declaredScope].contains(string(reply.detail["verification_scope"]))
    }

    func answering(pid: Int32?, spare: Int, context: MacOperationContext,
                   run: (MacOperationContext) async -> MacFourVerbsReply) async -> MacFourVerbsReply {
        guard context.movement == nil else { return await run(context) }
        let movement = Movement(spare: spare)
        let was = pid.flatMap { MacWindowThing.read(pid: $0, context: context) }
        let reply = await run(context.with(\.movement, movement).with(\.actSight, context.actSight ?? SightCarry()))
        let now = was.flatMap { was in pid.flatMap { MacWindowThing.read(pid: $0, since: was, context: context) } }
        let came = Self.came(of: reply, pid: pid ?? 0, was: was, now: now, movement: movement, context: context)
        guard reply.ok else { return reply.coming(came) }
        var detail = reply.detail
        switch (came.to, Self.string(detail["verification"]).flatMap(MotorVerificationState.init(rawValue:))) {
        case (.done, .unverified?):
            detail["status"] = .string("acted")
            detail["verification"] = .string(MotorVerificationState.notRequired.rawValue)
            detail["verified"] = nil
        case (.unknown, .notRequired?): detail["verification"] = .string(MotorVerificationState.unverified.rawValue)
        default: break
        }
        return MacFourVerbsReply(ok: true, text: reply.text, detail: detail).coming(came)
    }

    static func isUnproven(_ reply: MacFourVerbsReply, asBefore: Bool) -> Bool {
        guard reply.detail["verification"] == .string(MotorVerificationState.unverified.rawValue),
              let doubt = string(reply.detail["status_reason"]) else { return false }
        return heldDoubts.union(unreadChecks).contains(doubt) && !(asBefore && doubt == "opened_behind")
    }

    private static func came(of reply: MacFourVerbsReply, pid: Int32, was: MacWindowThing?, now: MacWindowThing?, movement: Movement,
                             context: MacOperationContext) -> ActCame {
        let own = reply.came
        guard reply.ok || outcomeUnknown(reply) || inputWentOut(reply) else { return own }
        let differing = was.flatMap { was in now?.differs(from: was, pid: pid) } ?? []
        let seen = was.flatMap { was in now?.said(since: was, pid: pid, differing: differing) } ?? (told: [], within: [])
        let save = saveReceipts(reply.detail).first { $0["written"] == .bool(true) }
        let file = string(save?["path"])
        let checked = save?["folder_matches"] == .bool(true) ? " in the requested folder" : ""
        var words = file.map { ["Saved to \($0)\(checked)."] } ?? []
        words += seen.told.filter { clause in file.map { !clause.contains($0) } ?? true }
        let reads = seen.told.isEmpty ? movement.reads(context: context) : []
        if !reads.isEmpty { words.append("It reads " + reads.map { "\"\($0)\"" }.joined(separator: ", ") + " now.") }
        func saying(_ parts: String?...) -> String {
            parts.compactMap { $0 }.reduce(into: [String]()) { said, part in
                if !part.isEmpty, !said.contains(where: { $0.contains(part) }) { said.append(part) }
            }.joined(separator: " ")
        }
        guard reply.made == nil else { return ActCame(own.to, saying(own.words, words.joined(separator: " "))) }
        let note = string(reply.detail["status_note"])
        guard reply.ok else { return ActCame(own.to, saying(own.words, note, words.joined(separator: " "))) }
        if isUnproven(reply, asBefore: movement.asBefore) { return ActCame(.unknown, saying(note, words.joined(separator: " "))) }
        let saw = string(reply.detail["saw"]).flatMap(Saw.init(rawValue:))
        guard movement.did(reply) || !differing.isEmpty || saw == .changed || saw == .elsewhere
                || reply.detail["verification"] == .string(MotorVerificationState.satisfied.rawValue) else {
            return ActCame(.unknown, saying(saw == .unchanged ? "Nothing I could see changed." : MacActClosedLoop.unreadableEffect,
                                            note == MacActClosedLoop.unreadableEffect ? nil : note))
        }
        let isUnread = string(reply.detail["status_reason"]).map(unreadChecks.contains) == true
        if words.isEmpty, !isUnread, note != MacActClosedLoop.unreadableEffect { words = note.map { [$0] } ?? [] }
        if words.isEmpty { words = seen.within }
        if words.isEmpty { words = [saw == .changed ? "The window reads differently now." : saw == .elsewhere ? "Another window is in front now." : "It is as asked."] }
        return ActCame(.done, saying(words.joined(separator: " "), isUnread ? note : nil))
    }

    static func saveReceipts(_ detail: [String: JSONValue]) -> [[String: JSONValue]] {
        ([.object(detail)] + array(detail["step_receipts"]).reversed()).compactMap { object($0)["saved_file"]?.objectValue }
    }
}

extension MacFourVerbsReply {
    private static let unlikeAsked: Set<String> = ["wrong_target", "acted_on_different_target", "acted_mismatch"]

    var made: ActCame? { detail[ActCame.key] == nil ? nil : ActCame(in: detail) }

    public var came: ActCame {
        if let made { return made }
        let first = text.prefix { !$0.isNewline }.trimmingCharacters(in: .whitespaces)
        let to: ActCame.To = detail["verification"] == .string(MotorVerificationState.failed.rawValue)
            || detail["status"]?.stringValue.map(Self.unlikeAsked.contains) == true ? .notDone
            : ok ? detail["verification"] == .string(MotorVerificationState.unverified.rawValue) ? .unknown : .done
            : MacFourVerbs.outcomeUnknown(self) ? .unknown : .notDone
        return ActCame(to, first.isEmpty ? nil : first)
    }

    func coming(_ came: ActCame) -> MacFourVerbsReply {
        let words = came.words?.split(whereSeparator: \.isNewline).joined(separator: " ")
        let own = self.came.words
        let isHeld = made != nil || own.map { words?.contains($0) == true } == true
        let rest = isHeld ? Self.text(text, without: own) : text
        var detail = detail
        detail[ActCame.key] = ActCame(came.to, words).json
        return .init(ok: ok, text: [words ?? "", rest].filter { !$0.isEmpty }.joined(separator: "\n"), detail: detail)
    }

    func led(by lead: String) -> MacFourVerbsReply { coming(ActCame(came.to, [lead, came.words ?? ""].filter { !$0.isEmpty }.joined(separator: " "))) }

    static func text(_ text: String, without words: String?) -> String {
        guard let words, !words.isEmpty, text.hasPrefix(words) else { return text }
        let rest = text.dropFirst(words.count)
        guard rest.isEmpty || rest.first?.isNewline == true else { return text }
        return String(rest.dropFirst())
    }
}
