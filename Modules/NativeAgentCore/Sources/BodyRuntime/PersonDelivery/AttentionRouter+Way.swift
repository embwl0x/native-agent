import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AttentionRouter+Way.swift` | The nearest quiet way to the user now: requested reminders even in an open conversation, other news held while the conversation is before them, here or on their phone, their own thread, the Mac they are at (unless they touched their phone since), else the phone, which stays owed while the Mac has told them; and which owed answers one phone alert tells together |

extension AttentionRouter {
    enum Way: Equatable { case ring, wait, letGo }

    struct Place {
        let isAtMac: Bool
        let isBeforeThem: Bool
        let hasPhone: Bool

        init(_ matter: Experience, delivery: AttentionDeliveryPorts, dataRoot: URL) {
            let conversation = ForPerson.conversation(matter)
            isAtMac = AttentionRouter.atMac() && delivery.phoneTouched().map { $0 <= MacPersonInput.lastInput } != false
            isBeforeThem = (isAtMac && conversation.map(InFront.shared.holds) == true) || conversation.map(delivery.isOnPhone) == true
            hasPhone = (try? PairedPhoneStore.pairedCountChecked(at: dataRoot.appendingPathComponent("paired_phones.json"))) != 0
        }
    }

    static func told(_ matter: Experience, at door: Door?) -> Bool {
        guard let door, let phase = matter.owes[door.key]?.phase else { return false }
        return phase == .accepted || phase == .dispatchStarted || phase == .outcomeUnknown
    }

    private static func threadDoor(_ matter: Experience) -> Door? {
        matter.owes.filter { $0.key.hasPrefix("deliver:") }.values.compactMap { Door(address: $0.to) }.first {
            switch $0 {
            case .telegram, .slack: true
            case .phone, .mac, .conversation: false
            }
        }
    }

    static func ringsAtOnce(_ matter: Experience) -> Bool {
        matter.face?.row?.tone == .failed || matter.face?.from == timed
    }

    static let timed = "intention"
    static let answer = ForPerson.answer
    static let written: Set<String> = [answer, "chat.post"]

    func toldTogether(_ owed: [Experience]) -> [Experience] {
        guard Self.suppression(.phone) == nil else { return [] }
        return owed.filter { matter in
            guard matter.owes[Door.phone.key]?.phase == .owed, Self.written.contains(matter.face?.from ?? ""), !Self.ringsAtOnce(matter),
                  Self.threadDoor(matter) == nil, ForPerson.conversation(matter) != nil else { return false }
            let place = Place(matter, delivery: delivery, dataRoot: dataRoot)
            return !place.isAtMac && Self.way(matter, .phone, place: place) == .ring
        }
    }

    static func order(_ door: Door) -> Int {
        switch door {
        case .telegram, .slack, .conversation: 0
        case .mac: 1
        case .phone: 2
        }
    }

    static func way(_ matter: Experience, _ door: Door, place: Place) -> Way {
        guard matter.owes[Door.phone.key] != nil, matter.owes[Door.mac.key] != nil else {
            return door == .phone && !place.hasPhone ? .letGo : .ring
        }
        if place.isBeforeThem && !matter.isReminder { return .wait }
        guard door == .phone || door == .mac else { return .ring }
        if told(matter, at: threadDoor(matter)) { return .letGo }
        guard place.hasPhone else { return door == .phone ? .letGo : .ring }
        if door == .mac { return place.isAtMac ? .ring : .letGo }
        return place.isAtMac && !ringsAtOnce(matter) && told(matter, at: .mac) ? .wait : .ring
    }
}
