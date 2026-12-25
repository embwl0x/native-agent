import Foundation
import NativeAgentCore
import NativeAgentShared
import Synchronization
// Blueprint: | `HeldNote.swift` | `HeldNote`: the one line a turn that waited a minute or more is told, how long and for what; sent with the request that goes on and kept in its conversation once answered |

public final class HeldNote: TurnPart, Sendable {
    public static let unset: HeldNote? = nil
    private let words = Mutex<String?>(nil)
    public init() {}

    var current: String? { words.withLock { $0 } }

    public func take() -> String? {
        words.withLock { words in
            defer { words = nil }
            return words
        }
    }

    package func waited(since start: Date, for hold: ProviderHold) {
        let what = switch hold.cause {
        case .noModel: "no account"
        case .modelUnavailable: "model unavailable"
        default: "\(ProviderHold.name(hold.provider)) · \(hold.reason.brief)"
        }
        waited(since: max(start, hold.since), reason: what)
    }

    func waited(since start: Date, reason: String) {
        let now = Date()
        let seconds = now.timeIntervalSince(start)
        guard seconds >= 60 else { return }
        let span = Duration.seconds(seconds).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 2))
        let zone = TimeZone.current
        let clock = NativeTimestampFormat.zoned(now, in: zone)
        words.withLock { $0 = "[Held \(span), \(reason), now \(clock) \(zone.identifier)]" }
    }
}
