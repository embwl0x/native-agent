import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `InlineInteractionCoordinator+Grants.swift` | What a permission card reads back from macOS: a row for each sense, dark until it opens, then what came in through it or where it would come from, one that also needs Full Mac saying so; and when every one asked for has had its answer |

extension InlineInteractionCoordinator {
    public func sensing(_ given: InlineCardModel, _ card: InlineInteraction, control: InlineInteractionDescriptor) async -> InlineCardModel {
        var model = given
        if (card.kind == .capability && card.state == .running) || ([.permission, .capability].contains(card.kind) && given.state == .failed) {
            if await SystemPermissionPreflight.cardReadings(card.allTargets, mode: card.mode).contains(where: { $0.reading.needsRestart }) {
                model.restartNote = InlineCards.restartWords
            }
            return model
        }
        guard card.kind == .permission, card.state.isOpen, control.control == .macPermissionGrant else { return given }
        let readings = await SystemPermissionPreflight.cardReadings(card.allTargets, mode: card.mode)
        guard !readings.isEmpty else { return given }
        if card.waitingOn == .restart, !readings.contains(where: { $0.reading.needsRestart }) {
            model.restartNote = nil
            model.busyNote = nil
            model.primaryLabel = "Continue"
        }
        let fullMac: Bool
        do { fullMac = try await Task.detached { try InlineInteractionRegistry.macControlPostureAllowsCategories(dataRoot: self.dataRoot) }.value }
        catch {
            recordControlFailure(card.id, error: error)
            fullMac = false
        }
        for (target, reading) in readings { model.senses.append(await sense(target, reading, fullMac: fullMac)) }
        if card.allTargets.allSatisfy({ $0.hasPrefix("privacy:") || $0.hasPrefix("applescript:") }) {
            model.takes = []
            if card.state == .pending, readings.count > 1 { model.primaryLabel = "Review permissions" }
        }
        do { model.phone = try await Birth.raised(card, dataRoot: dataRoot) && PhoneInvite.wanted(dataRoot: dataRoot) }
        catch { recordControlFailure(card.id, error: error) }
        return model
    }

    private func sense(_ target: String, _ reading: SystemPermissionSnapshot, fullMac: Bool) async -> PartFace.Row {
        let known = SystemPermissionSense.named(target)
        let purpose = known?.purpose ?? "work in " + InlineInteractionRegistry.macCapabilityDisplayName(target) + " when you ask"
        let waits = known?.needsFullMac == true && !fullMac
        let trust = [PartFace.Action(id: "trust", label: "Open Trust", open: "page:trust/trust.preset")]
        func row(_ detail: String, _ tone: PartFace.Tone?, _ actions: [PartFace.Action]? = nil) -> PartFace.Row {
            .init(id: "sense:" + target, title: known?.name ?? InlineInteractionRegistry.macCapabilityDisplayName(target),
                  detail: detail, symbol: reading.capability.symbol, tone: tone, actions: actions)
        }
        let promise = purpose.prefix(1).uppercased() + purpose.dropFirst()
        switch reading.status {
        case .granted where waits:
            return row(reading.needsRestart ? "On after one restart. I also need Full Mac." : "On. I also need Full Mac.", nil, trust)
        case .granted where reading.needsRestart:
            return row("On, and it works after one restart.", nil)
        case .granted:
            if let limit = reading.limit { return row(limit + ".", .done) }
            guard let source = known?.source else { return row("On. I can " + purpose + ".", .done) }
            let line = await GrantedReadings.line(source, dataRoot: dataRoot)
            if let missing = await GrantedReadings.nothingYet(source, line: line, dataRoot: dataRoot) {
                return row(missing, .done, [.init(id: "accounts", label: "Open Internet Accounts", open: "settings:accounts")])
            }
            guard let line else {
                return row("macOS allows it, but I can't read it yet.", nil,
                    [.init(id: "access", label: "Check access", open: "page:trust/integration." + source)])
            }
            return row(line, .done)
        case .restricted:
            return row("This Mac's administrator keeps it off.", .quiet)
        case .denied, .notDetermined:
            if let limit = reading.limit { return row(limit + ". I can't read existing events.", .quiet) }
            return waits ? row(promise + ", once Trust stands at Full Mac.", .quiet, trust) : row(promise + ".", .quiet)
        case .unknown:
            return reading.appClosed ? row(promise + ".", .quiet) : row("macOS hasn't said whether this is on.", nil)
        }
    }

    func isGrantSetup(_ card: InlineInteraction) async -> Bool {
        guard card.kind == .permission, card.continuation?.toolName == nil else { return false }
        if card.continuation?.state == .invalidated { return true }
        do { return try await Birth.raised(card, dataRoot: dataRoot) }
        catch { recordControlFailure(card.id, error: error); return false }
    }

    func everyGrantAnswered(_ card: InlineInteraction, readings: [(id: String, reading: SystemPermissionSnapshot)]) -> Bool {
        if card.waitingOn == .restart, !begunHere.contains(card.id) { return true }
        let shown = Set(card.answeredGrants ?? [])
        guard case .target(let id)? = SystemPermissionPreflight.waitingOn(readings, passed: shown) else { return false }
        return shown.contains(id)
    }

    func settledGrants(_ card: InlineInteraction, readings: [(id: String, reading: SystemPermissionSnapshot)]) -> String {
        var on: [String] = [], off: [String] = [], unknown: [String] = [], limited: [String] = []
        for target in card.allTargets where SystemPermissionPreflight.cardSettingsCapability(target) == nil {
            on.append(InlineInteractionRegistry.macCapabilityDisplayName(target))
        }
        for (target, reading) in readings {
            let name = InlineInteractionRegistry.macCapabilityDisplayName(target)
            if let limit = reading.limit { limited.append(name + " · " + limit); continue }
            switch reading.status {
            case .granted: on.append(name)
            case .unknown: unknown.append(name)
            default: off.append(name)
            }
        }
        func says(_ names: [String], _ one: String, _ many: String) -> String {
            InlineInteractionRegistry.englishList(names) + (names.count == 1 ? one : many)
        }
        let left = off.isEmpty ? nil : says(off, " is off", " are off")
        let unread = unknown.isEmpty ? nil : "I couldn't check " + InlineInteractionRegistry.englishList(unknown)
        let summary = [on.isEmpty ? nil : says(on, " is on", " are on"), left, unread].compactMap { $0 }
        return (summary + limited).joined(separator: ". ")
    }
}
