import Foundation
import UserNotifications
import NativeAgentShared
import Observation
// Blueprint: | `PhoneDestinations.swift` | The one destination being opened, saved until it is reached: held through unlock, pairing and the Mac's next reading, and ended on arrival or with a line that says why not |

@MainActor @Observable
final class PhoneDestinations {
    static let shared = PhoneDestinations()

    enum Step: Equatable {
        case hold
        case reading
        case wait
        case page(String)
        case chat(String, message: String?)
        case ask(String)
        case desk(MobileFaceDestination)
        case inbox(MobileFaceDestination)
        case ended(String)
    }

    struct Move: Equatable {
        let id: UUID
        let step: Step
    }

    private static let key = "NativeAgentMobile.pendingDestination.v1"
    private(set) var pending: PhoneDestination?
    private(set) var hasShownWait = false
    @ObservationIgnored private var reading: UUID?
    private var attempted: UUID?
    private var readSucceeded = false

    private init() {
        pending = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(PhoneDestination.self, from: $0) }
    }

    func open(_ destination: PhoneDestination) {
        hasShownWait = false
        attempted = nil
        readSucceeded = false
        keep(destination)
    }

    func arrived(_ id: UUID) {
        guard pending?.id == id else { return }
        keep(nil)
    }

    func showedWait() { hasShownWait = true }

    private func keep(_ destination: PhoneDestination?) {
        pending = destination
        guard let destination, let data = try? JSONEncoder().encode(destination) else {
            return UserDefaults.standard.removeObject(forKey: Self.key)
        }
        UserDefaults.standard.set(data, forKey: Self.key)
    }

    private var needsReading: Bool {
        pending.map { $0.id != reading && !readSucceeded } ?? false
    }

    func contactSucceeded() {
        if needsReading { Task { await read() } }
    }

    func read() async {
        guard let destination = pending, needsReading else { return }
        if case .desk = destination.place { return }
        let id = destination.id
        reading = id
        defer { if reading == id { reading = nil } }
        let sync = iCloudSyncEngine.shared
        let pairing = sync.pairingStore?.iCloudPairingSecret
        if case .alert(let event) = destination.place {
            guard let pairing, pairingStep(destination) == nil, let fingerprint = AgentNameCache.fingerprint(pairing),
                  let container = Bundle.main.object(forInfoDictionaryKey: "NativeAgentICloudContainerID") as? String else { return }
            do {
                let letter = try await MobileNotificationRouting.letter(event, pairing: fingerprint, container: container)
                guard pending?.id == id, pairing == sync.pairingStore?.iCloudPairingSecret else { return }
                guard let letter, letter.id == event, letter.sender == "mac", letter.verifySignature(secret: pairing),
                      let metadata = letter.metadata, metadata["kind"] == "notification", metadata["userInfo.eventId"] == event,
                      let source = metadata["userInfo.source"]?.trimmedNonEmpty, source != "notification_preparation_failed",
                      metadata[BridgeMessage.notificationPairingKey].map({ $0 == fingerprint }) ?? true else {
                    arrived(id)
                    SystemToastCenter.shared.push(info: "I can’t find a matching alert on this Mac anymore.")
                    return
                }
                let routed = try MobileNotificationRouting.routed(letter, pairing: fingerprint, metadata: metadata)
                open(PhoneDestination(notification: routed.userInfo, envelope: letter))
            } catch {
                if pending?.id == id { attempted = id }
            }
            return
        }
        let drained = await iCloudBridge.shared.drainDeviceTransportResult()
        let group: NAMobileSnapshotGroup? = switch destination.place {
        case .item: .activity
        case .request: .core
        default: nil
        }
        let faces = await sync.refreshPages(checking: group == nil ? nil : "inbox")
        let received: Bool
        if let group {
            let loaded = group == .activity ? await sync.refreshInboxSnapshot() : await sync.refreshApprovalsSnapshot() != nil
            received = loaded && sync.inboxSnapshotIsCurrent(group, checked: drained.checked)
                && pairing != nil && pairing == sync.pairingStore?.iCloudPairingSecret
        } else if case .success = drained.result { received = true }
        else { received = false }
        guard pending?.id == id else { return }
        attempted = id
        readSucceeded = faces && received
    }

    var move: Move? { pending.map { Move(id: $0.id, step: step($0)) } }

    private func waiting(_ destination: PhoneDestination) -> Step {
        attempted == destination.id ? .wait : .reading
    }

    private func pairingStep(_ pending: PhoneDestination) -> Step? {
        if case .page = pending.place, pending.pairing == nil { return nil }
        guard let secret = iCloudSyncEngine.shared.pairingStore?.iCloudPairingSecret else { return .hold }
        if let pairing = pending.pairing, pairing != AgentNameCache.fingerprint(secret),
           pairing != PhoneTurnActivity.shared.activityPushPairing {
            return .ended("That came from an earlier pairing. Look for it on the Mac you used then.")
        }
        return nil
    }

    private func step(_ pending: PhoneDestination) -> Step {
        if let held = pairingStep(pending) { return held }
        let sync = iCloudSyncEngine.shared
        switch pending.place {
        case .alert: return waiting(pending)
        case .page(let screen): return .page(screen)
        case .chat(let session): return .chat(session, message: pending.message)
        case .ask(let id):
            switch PhoneRequests.shared.standing(of: id) {
            case .waiting: return .ask(id)
            case .closed(let words): return .ended(words)
            case .unknown: return attempted == pending.id ? .wait : .hold
            }
        case .desk(let handle): return .desk(.item(page: "desk", item: handle))
        case .request(let id):
            if Self.row(id) != nil { return .inbox(.row(page: "inbox", row: id)) }
            if let request = sync.approvals.first(where: { $0.id == id }) {
                return request.outcome == .pending ? waiting(pending) : .ended("\(request.title): \(request.decisionSummary).")
            }
            return isNewer("approvals.json", than: pending) ? .ended("This request is no longer in your Inbox.") : waiting(pending)
        case .item(let id):
            if Self.row(id) != nil { return .inbox(.row(page: "inbox", row: id)) }
            guard let item = sync.inboxItems.first(where: { $0.id == id }) else {
                return isNewer("inbox.json", than: pending) ? .ended("This is no longer in your Inbox.") : waiting(pending)
            }
            return ["archived", "dismissed"].contains(item.status) ? .ended("\(item.title) is put away, under Earlier in your Inbox.") : waiting(pending)
        }
    }

    func showedRow(_ row: String) {
        guard let pending, let event = pending.event, case .inbox(.row("inbox", let id)) = step(pending), id == row else { return }
        arrived(pending.id)
        Task { await iCloudBridge.shared.tellKnown([KnownWord(event: event, at: Date())], pairing: pending.pairing) }
    }

    static func row(_ id: String, page: String = "inbox") -> (section: PartFace.Section, row: PartFace.Row)? {
        for section in iCloudSyncEngine.shared.faces[page]?.drawnFace?.sections ?? [] {
            if let row = section.allRows.first(where: { $0.id == id }) { return (section, row) }
        }
        return nil
    }

    private func isNewer(_ file: String, than destination: PhoneDestination) -> Bool {
        guard readSucceeded, iCloudSyncEngine.shared.faces.checked("inbox") else { return false }
        guard let since = destination.since else { return true }
        return iCloudSyncEngine.shared.snapshotReadRevisions[file].map { $0 >= since.timeIntervalSince1970 } ?? false
    }
}
