import Foundation
import Observation
// Blueprint: | `MicrophoneFloor.swift` | Who holds the Mac microphone: one recording at a time, and the newest press takes it from the one before |

@Observable
@MainActor
public final class MicrophoneFloor {
    public static let shared = MicrophoneFloor()

    private struct Holder {
        let id: ObjectIdentifier
        let yield: @MainActor () -> Void
    }

    private var holder: Holder?

    private init() {}

    public var isHeld: Bool { holder != nil }

    public func take(_ taker: AnyObject, yield: @escaping @MainActor () -> Void) {
        let earlier = holder
        holder = Holder(id: ObjectIdentifier(taker), yield: yield)
        earlier?.yield()
    }

    public func release(_ taker: AnyObject) -> Bool {
        guard holder?.id == ObjectIdentifier(taker) else { return false }
        holder = nil
        return true
    }
}
