import Observation
import SwiftUI
// Blueprint: | `ConversationHand.swift` | `ConversationHand`: the one owner of what the user holds in a conversation (`InHand`), shared by every window that shows it: what was taken last, whatever it was, until another is taken, it is let go or a send reserves it; a name held on a live face (`FaceAttention`) is held here too and either one's letting go lets go of both; `HandTake`: what one press of a send took out of the hand, there for no other send, gone once it went and back in the hand when it was refused, or dropped with neither said, unless something was taken since; and `ConversationHands`, one hand for each conversation and each ask bar, every one of them letting go of a Desk question once it is answered from any |

@MainActor public protocol FaceEscapeHolder: AnyObject {
    func putBack() -> Bool
    func closes() -> Bool
    func letGo() -> Bool
}

extension FaceEscapeHolder {
    public func putBack() -> Bool { false }
    public func closes() -> Bool { false }
    public func letGo() -> Bool { false }
}

@MainActor public final class HandTake {
    public let thing: InHand
    fileprivate let id = UUID()
    fileprivate var hand: ConversationHand?
    fileprivate let restore: (@MainActor (ConversationHand, InHand) -> Void)?

    fileprivate init(_ thing: InHand, from hand: ConversationHand, restore: (@MainActor (ConversationHand, InHand) -> Void)?) {
        (self.thing, self.hand, self.restore) = (thing, hand, restore)
    }

    public func went() { hand = nil }

    public func refused() {
        let hand = hand
        self.hand = nil
        hand?.takeBack(thing, reserved: id, restore)
    }

    isolated deinit { hand?.takeBack(thing, reserved: id, restore) }
}

@MainActor @Observable public final class ConversationHand: FaceEscapeHolder {
    public private(set) var thing: InHand?
    @ObservationIgnored private weak var face: FaceAttention?
    @ObservationIgnored private weak var last: HandTake?
    @ObservationIgnored private var reserved: UUID?
    @ObservationIgnored public var cameWith: (pictures: [String], asking: String?) = ([], nil)

    public init() {}

    public func take(_ next: InHand?) { take(next, on: nil) }

    func take(_ next: InHand?, on face: FaceAttention?) {
        reserved = nil
        if thing != next { thing = next }
        let before = self.face
        self.face = face
        if before !== face { before?.letGo() }
    }

    @discardableResult public func letGo() -> Bool {
        guard thing != nil else { return false }
        take(nil, on: nil)
        return true
    }

    public func reserve() -> HandTake? {
        guard let thing else { return nil }
        let take = HandTake(thing, from: self, restore: face?.mark())
        letGo()
        (last, reserved) = (take, take.id)
        return take
    }

    func holds(_ face: FaceAttention) -> Bool { self.face === face && thing != nil }

    func letGo(of face: FaceAttention) {
        guard self.face === face else { return }
        self.face = nil
        if thing != nil { thing = nil }
    }

    fileprivate func takeBack(_ thing: InHand, reserved id: UUID, _ restore: (@MainActor (ConversationHand, InHand) -> Void)?) {
        guard reserved == id, self.thing == nil else { return }
        if let restore { restore(self, thing) } else { take(thing) }
    }

    fileprivate func move(to other: ConversationHand) {
        if let last, reserved == last.id, other.thing == nil {
            last.hand = other
            (other.last, other.reserved, reserved) = (last, last.id, nil)
        }
        guard let thing else { return }
        letGo()
        guard other.thing == nil else { return }
        other.take(thing)
        (other.cameWith, cameWith) = (cameWith, ([], nil))
    }
}

@MainActor public final class ConversationHands {
    private var held: [String: ConversationHand] = [:]

    public init() {}

    public subscript(session: String) -> ConversationHand {
        if let hand = held[session] { return hand }
        let hand = ConversationHand()
        held[session] = hand
        return hand
    }

    public func answered(_ question: String) {
        for hand in held.values where hand.thing?.asked == question { hand.letGo() }
    }

    public func holds(_ session: String) -> Bool { held[session]?.thing != nil }

    public func move(from place: String, to session: String) {
        guard place != session, let from = held[place] else { return }
        from.move(to: self[session])
    }
}
