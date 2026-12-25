import Foundation
import NativeAgentShared
import UserNotifications
// Blueprint: | `PhoneRequests+Asks.swift` | What the agent asks the user for on this phone, a place or a photo: it waits here until it is answered or taken back, opens straight to the camera, the photos or the yes, and stays when putting it together fails |

extension PhoneRequests {
    enum AskStanding: Equatable {
        case unknown
        case waiting
        case closed(String)
    }

    var asks: [PhoneRequest] {
        records.filter { $0.request.staysUntilAnswered && $0.request.kind.isAsk && $0.result == nil && !answering.contains($0.request.id) }
            .map(\.request)
    }

    static func question(_ request: PhoneRequest) -> String {
        switch request.kind {
        case .currentLocation: "Share where you are?"
        case .capturePhoto: "Take a photo for me?"
        default: "Choose a photo for me?"
        }
    }

    func standing(of id: String) -> AskStanding {
        if let record = records.first(where: { $0.request.id == id }) {
            return record.result == nil ? .waiting : .closed("I already have your answer to that.")
        }
        guard let ended = replay.last(where: { $0.id == id }) else { return .unknown }
        return .closed(ended.state == .completed ? "I already have your answer to that." : "I'm no longer asking for that.")
    }

    func isHeld(_ request: PhoneRequest) -> Bool {
        if active?.request.id == request.id { return true }
        guard request.staysUntilAnswered,
              let record = records.first(where: { $0.request.id == request.id && $0.result == nil }) else { return false }
        return record.pairing == AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests)
    }

    func open(_ id: String) async {
        guard let request = asks.first(where: { $0.id == id }) else { return }
        troubles[id] = nil
        if request.kind == .capturePhoto {
            guard await openCamera(request) else { return }
        }
        guard asks.contains(where: { $0.id == id }) else { return }
        opened = request
    }

    func decline(_ request: PhoneRequest) {
        answer(request) { await self.complete(request.id, status: .cancelled) }
    }

    func answer(_ request: PhoneRequest, _ work: @escaping @MainActor () async -> Void) {
        guard records.contains(where: { $0.request.id == request.id && $0.result == nil }),
              answering.insert(request.id).inserted else { return }
        if opened?.id == request.id { opened = nil }
        Task {
            await work()
            answering.remove(request.id)
        }
    }

    func couldNot(_ request: PhoneRequest, _ reason: String) async {
        guard request.staysUntilAnswered else {
            await complete(request.id, status: .failed, message: reason)
            return
        }
        stopLocating(request.id)
        troubles[request.id] = reason
    }

    func takeBack(_ id: String) {
        if let index = records.firstIndex(where: { $0.request.id == id }) {
            guard records[index].result == nil else { return }
            remember(records.remove(at: index), state: .cancelled)
        } else if !replay.contains(where: { $0.id == id }) {
            replay.append(Replay(id: id, state: .cancelled))
        }
        closeAsk(id)
    }

    func closeAsk(_ id: String) {
        if opened?.id == id { opened = nil }
        stopLocating(id)
        troubles[id] = nil
        Task {
            let center = UNUserNotificationCenter.current()
            let gone = await center.deliveredNotifications()
                .filter { $0.request.content.userInfo["itemId"] as? String == id }.map(\.request.identifier)
            center.removeDeliveredNotifications(withIdentifiers: gone)
        }
    }
}
