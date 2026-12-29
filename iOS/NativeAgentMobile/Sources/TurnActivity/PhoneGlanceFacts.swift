import Foundation
import NativeAgentShared
import Observation
import WidgetKit
// Blueprint: | `PhoneGlanceFacts.swift` | The one thing for the user now, an ask this phone holds or else what the Mac last said waits, left for the widget when it changes, with the pairing it came from and never past it |

@MainActor
final class PhoneGlanceFacts {
    static let shared = PhoneGlanceFacts()
    private static let worthTellingAgain: TimeInterval = 15 * 60
    private var kept = PhoneGlance.kept()
    private var watch: Task<Void, Never>?

    private init() {}

    func follow() {
        guard watch == nil else { return }
        let changes = Observations { Self.reading }
        watch = Task { [weak self] in
            for await _ in changes { self?.publish() }
        }
    }

    func publish() {
        switch Self.reading {
        case .notReadYet:
            if let pairing = ChatStore.shared.currentPairing, let kept, kept.pairing != pairing { leave(nil) }
        case .unpaired: leave(nil)
        case .now(var glance):
            if let kept, kept.pairing == glance.pairing { glance.heardAt = [glance.heardAt, kept.heardAt].compactMap(\.self).max() }
            leave(glance)
        }
    }

    private func leave(_ glance: PhoneGlance?) {
        if let glance, let kept, glance.pairing == kept.pairing, glance.kind == kept.kind, glance.since == kept.since, glance.link == kept.link,
           (glance.heardAt ?? .distantPast).timeIntervalSince(kept.heardAt ?? .distantPast) < Self.worthTellingAgain { return }
        guard glance != kept else { return }
        do {
            try PhoneGlance.keep(glance)
            kept = glance
            WidgetCenter.shared.reloadTimelines(ofKind: PhoneGlance.widgetKind)
        } catch {
            PhoneNoticeCauses.shared.noted("The widget may show something older than what waits for you.", cause: error.localizedDescription)
        }
    }

    private enum Reading: Equatable, Sendable {
        case notReadYet
        case unpaired
        case now(PhoneGlance)
    }

    private static var reading: Reading {
        guard let store = iCloudSyncEngine.shared.pairingStore else { return .notReadYet }
        guard let pairing = AgentNameCache.fingerprint(store.iCloudPairingSecret) else { return store.material == .removed ? .unpaired : .notReadYet }
        let heardAt = iCloudBridge.shared.lastMacConfirmationAt
        if let ask = PhoneRequests.shared.asks.first(where: { PhoneRequests.shared.isHeld($0) }) {
            return .now(PhoneGlance(kind: .question, pairing: pairing, since: ask.askedAt, heardAt: heardAt,
                                    link: PhoneGlance.link("ask", id: ask.id, pairing: pairing, since: ask.askedAt)))
        }
        guard let now = PhoneHand.shared.now else { return .notReadYet }
        guard let waits = now.waits else { return .now(PhoneGlance(kind: .rest, pairing: pairing, heardAt: heardAt)) }
        let kind: PhoneGlance.Kind = switch waits.kind {
        case .question: .question
        case .promise: .promise
        case .result: .result
        }
        return .now(PhoneGlance(kind: kind, pairing: pairing, since: waits.since, heardAt: heardAt,
                                link: PhoneGlance.link(waits.place, id: waits.id, pairing: pairing, since: waits.since, message: waits.message)))
    }
}
