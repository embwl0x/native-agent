import SenseCore
import Foundation
import NativeAgentShared
import PersistenceCore
import DeskCore
import Observation
// Blueprint: | `ConnectorFace+Phone.swift` | Connectors' iPhone, one row whose own line is the present step (iCloud, compare the code and Pair, confirm on the phone, connected) with the act that step needs; under it the paired phones with Remove, notifications, phone senses (`ConnectorFace+PhoneSenses.swift`) and the pairing key; an act is drawn with what it does, wherever it stands; each row is a door call, and the pairing verbs no other verb runs run here |

enum ConnectorFaceChange {
    struct PhoneDidChange: NotificationCenter.MainActorMessage {
        typealias Subject = NSObject
    }
}

extension NativeAgentEngine {
    @MainActor func watchPhoneFace() {
        sync.observeStatus()
        Task { [countsStatus, sync] in
            await countsStatus.observePhoneFace(sync)
        }
    }

    var phoneFacePaths: [URL] { [dataRoot.appendingPathComponent("paired_phones.json"), PhoneSenseHistory.url(dataRoot),
                                       PhoneSenseHistory.setupCheckURL(dataRoot)] }

    @concurrent func phoneFaceRow() async -> PartFace.Row {
        let state = await sync.phoneFaceState
        let phones = state.phones.filter { $0.status != .removed }
        let asking = phones.first { $0.status == .pending }
        let confirming = phones.contains { $0.status == .paired && $0.confirmationOwed }
        typealias Act = (press: PartFace.Action, means: String?)
        func pair(_ phone: PairedPhoneStore.Phone) -> Act {
            (.init(id: "pair", label: "Pair", role: .primary, doors: ["mac"], call: .init("pairing.pair", ["id": .string(phone.id)])),
             "Code \(phone.code). \(NAPairingConfirmation.compare)")
        }
        func remove(_ phone: PairedPhoneStore.Phone) -> Act {
            (.init(id: "remove", label: "Remove", role: .destructive, doors: ["mac"], call: .init("pairing.remove", ["id": .string(phone.id)])),
             "Removing it stops it from answering approvals.")
        }
        func row(_ id: String, _ title: String, _ words: String?, value: String? = nil, symbol: String, tone: PartFace.Tone? = nil, _ acts: [Act],
                 rows: [PartFace.Row]? = nil) -> PartFace.Row {
            let words = ([words] + acts.map { $0.means }).compactMap { $0 }
            return .init(id: id, title: title, detail: words.isEmpty ? nil : words.joined(separator: " "), value: value, symbol: symbol, tone: tone,
                         actions: acts.map { $0.press }, rows: rows)
        }
        let check: Act = (.init(id: "check", label: "Check iCloud delivery", role: .primary, call: .init("pairing.check_delivery"),
                                unavailable: state.isCheckingPairing ? "Checking now" : nil), nil)
        let newKey = "A new key stops the old one at once. Keep both apps open while iCloud brings it to each paired iPhone and iPad."
        let rotate: Act = (.init(id: "rotate", label: "Regenerate", role: .destructive, doors: ["mac"], call: .init("pairing.rotate"),
                                 confirm: "Regenerate the pairing key? " + newKey), newKey)
        let here: Act = (.init(id: "use-here", label: "Use my iPhone with this Mac", role: .primary, doors: ["mac"], call: .init("pairing.use_here")),
                         "Moving here switches every iPhone and iPad on this account. Unsent messages stay on each device.")
        let move = state.phonePairedElsewhere ? [here] : []
        let broken = state.connection?.transport.state == .broken
        let step: (words: String, tone: PartFace.Tone?, acts: [Act])
        if let error = state.pairingError {
            step = (error, .failed, [check] + move)
        } else if let pairing = state.connection?.pairing, pairing.state == .broken {
            step = (pairing.line + " Regenerate it, then pair the phone again.", .failed, [rotate, check] + move)
        } else if state.phonePairedElsewhere {
            step = (NAPhoneStanding.elsewhere, .attention,
                    [here, check])
        } else if let asking {
            step = (NAPairingConfirmation.purpose + ".", .attention, [pair(asking), remove(asking), check])
        } else if confirming {
            step = (state.connection.map { Self.phoneWords($0.pairing) } ?? "Paired here. Open NativeAgent on the phone so it can confirm.", .attention, [check])
        } else if phones.isEmpty {
            let open = NAPairingConfirmation.setup
            step = (broken ? state.connection.map { Self.phoneWords($0.transport) } ?? open
                        : state.standing?.connected == true ? "Your iPhone chats here but isn't paired, so it can't approve. " + open : open,
                    broken ? .failed : .quiet, [check])
        } else if let headline = state.connection?.headline {
            step = (Self.phoneWords(headline), headline.state == .holds ? .live : headline.state == .waiting ? nil : .failed, [check])
        } else {
            step = (state.status, .quiet, [check])
        }
        var rows = phones.filter { phone in phone.id != asking?.id || !step.acts.contains { $0.press.id == "pair" } }.map { phone -> PartFace.Row in
            let approves = phone.status == .paired && !phone.confirmationOwed
            let local = approves ? "Can approve" : phone.status == .paired ? "Waiting for it to confirm" : "Waiting to pair"
            return row("phone:" + phone.id, "iPhone or iPad", phone.status == .pending || phones.count == 1 && approves ? nil : "Code: \(phone.code).",
                value: state.phonePairedElsewhere ? "Not connected here" : local, symbol: "iphone",
                (phone.status == .pending && !state.phonePairedElsewhere ? [pair(phone)] : []) + [remove(phone)])
        }
        if let message = state.message { rows.append(.init(id: "iphone.devices-error", title: "Paired phones", detail: message, tone: .failed)) }
        if !state.phonePairedElsewhere, phones.contains(where: { $0.status == .paired }) { rows.append(await phoneNotificationRow()) }
        rows.append(await phoneSensesRow())
        if step.acts.first?.press.id != "rotate" { rows.append(row("iphone.rotate", "Pairing key", nil, symbol: "key", [rotate])) }
        return row("iphone", "iPhone", step.words, value: state.isCheckingPairing ? "Checking iCloud" : nil, symbol: "iphone", tone: step.tone,
                   step.acts, rows: rows)
    }

    private static func phoneWords(_ fact: NAPhoneConnection.Fact) -> String {
        fact.line + (fact.state == .holds ? "" : fact.lever.map { " " + $0 } ?? "")
    }

    @concurrent nonisolated private func phoneNotificationRow() async -> PartFace.Row {
        do {
            let phone = try await APNSSender().notificationReadiness(dataRoot: dataRoot)
            return .init(id: "iphone.notifications", title: "Notifications on the phone", detail: phone.supported
                ? "They go through iCloud, and the phone's own notification settings and Focus decide what shows." : phone.detail,
                         value: phone.supported ? "Paired" : "Not ready", symbol: "bell")
        } catch {
            return .init(id: "iphone.notifications", title: "Notifications on the phone", detail: "I couldn't read whether they work. " + error.localizedDescription,
                         symbol: "bell", tone: .failed)
        }
    }

    @MainActor func pairingCheckDelivery() throws -> HostVerbEffect {
        _ = try pairingOwner()
        return { [self] in
            guard !sync.isCheckingPairing else { return "An iCloud delivery check is already running." }
            await sync.checkPairingDelivery()
            return sync.pairingError ?? "iCloud delivery was checked. Tap Check for Mac on your phone."
        }
    }

    @MainActor func pairingUseHere() throws -> HostVerbEffect {
        let owner = try pairingOwner()
        return {
            guard await owner.bridge.usePhoneHere() else {
                throw PartCallError(code: "pairing_failed", message: "This Mac could not take the iPhone pairing. Check iCloud and try again.")
            }
            return "I’ve switched the connection to this Mac in iCloud. Open NativeAgent on your iPhone and match the code if asked."
        }
    }

    @MainActor func pairingRotate() throws -> HostVerbEffect {
        _ = try pairingOwner()
        return { [self] in
            let published = await sync.regenerateSecret()
            if let error = sync.pairingError { throw PartCallError(code: "rotate_failed", message: error) }
            return published ? "A new pairing key was made; iCloud is delivering it to each paired iPhone and iPad."
                : "A new pairing key was made, but iCloud has not taken it yet; it is delivered at the next sync. Don't rotate again: the old key already stopped working."
        }
    }

    @MainActor func pairingPair(_ id: String) throws -> HostVerbEffect {
        _ = try pairingOwner()
        let phone = try NamedRow.find(id, kind: "phone", in: sync.phones, ids: { [$0.id, String($0.id.prefix(8)), $0.code] }, shown: { $0.code })
        guard phone.status != .removed else { throw NamedRow.stale("That phone was removed from the paired list.") }
        return {
            try await self.interactions.pairPhone(phone.id)
            await self.interactions.phoneDecided(phone.id, paired: true)
            return "Paired on this Mac. The phone confirms as soon as it hears from this Mac, then it can approve."
        }
    }

    @MainActor private func pairingOwner() throws -> DeviceSync {
        guard let owner = sync.owner else { throw PartCallError(code: "pairing_unavailable", message: "Pairing is unavailable on this Mac.") }
        return owner
    }
}
