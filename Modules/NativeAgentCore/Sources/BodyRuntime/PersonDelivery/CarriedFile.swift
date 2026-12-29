import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `CarriedFile.swift` | `CarriedFile`: the picture or file a matter takes with its words, and what a door that took the words did with it, kept as that delivery's evidence and on each file of a reply; whether it went, went as a smaller copy, stands in the conversation, was not sent or is unconfirmed is said from here alone |

public enum CarriedFile: Sendable, Equatable, Codable {
    case went
    case smaller
    case stays
    case withheld(String)
    case unconfirmed(String)

    static let changed = CarriedFile.withheld("the kept copy is gone or no longer holds what was shown")
    private static let unreadable = CarriedFile.withheld("the kept copy could not be prepared for sending")
    static func unavailable(_ error: any Error) -> CarriedFile { error is KeptCopy.Changed ? .changed : .unreadable }
    static let source = "carried"
    private static let smallerSource = "carried.smaller"
    private static let withheldSource = "carried.withheld"
    private static let unconfirmedSource = "carried.unconfirmed"

    static func carried(_ path: String) -> Experience.Ref { .init(source: source, id: path) }

    static func path(_ matter: Experience) -> String? {
        matter.face?.artifacts.first { $0.source == source }?.id
    }

    init?(_ evidence: Experience.Ref?) {
        switch evidence?.source {
        case Self.source?: self = .went
        case Self.smallerSource?: self = .smaller
        case Self.withheldSource?: self = .withheld(evidence?.id ?? "")
        case Self.unconfirmedSource?: self = .unconfirmed(evidence?.id ?? "")
        default: return nil
        }
    }

    func evidence(of path: String) -> Experience.Ref? {
        switch self {
        case .stays: nil
        case .went: Self.carried(path)
        case .smaller: Experience.Ref(source: Self.smallerSource, id: path)
        case .withheld(let reason): Experience.Ref(source: Self.withheldSource, id: reason)
        case .unconfirmed(let reason): Experience.Ref(source: Self.unconfirmedSource, id: reason)
        }
    }

    init(_ outcome: NotificationDeliveryOutcome) {
        switch outcome {
        case .delivered: self = .went
        case .notDelivered(let reason): self = .withheld(reason)
        case .unknown(_, let reason): self = .unconfirmed(reason)
        case .suppressed(let preference): self = .withheld(preference)
        case .deferred, .waiting: self = .withheld("not sent yet")
        }
    }

    var words: String {
        switch self {
        case .went: "words and file"
        case .smaller: "words and a smaller copy of the file; the full size stands on the Mac"
        case .stays: "a notice of the words; the file stands in the conversation"
        case .withheld(let reason): "words only, the file did not go: " + reason
        case .unconfirmed(let reason): "words; whether the file arrived is unconfirmed: " + reason
        }
    }

    var isUnconfirmed: Bool { if case .unconfirmed = self { true } else { false } }

    var trouble: String? {
        switch self {
        case .went, .smaller, .stays: nil
        case .withheld(let reason), .unconfirmed(let reason): reason
        }
    }

    func note(_ name: String, door: String) -> String? {
        switch self {
        case .went, .stays: nil
        case .smaller: "`\(name)` is too big for \(door), so this is a smaller copy. The full size is on your Mac."
        case .changed: "`\(name)` is gone or changed since I attached it, so I didn't send it."
        case .unreadable: "I couldn't prepare `\(name)` for \(door), so I didn't send it."
        case .withheld: "\(door) wouldn't take `\(name)`, so it isn't here. It's kept on your Mac."
        case .unconfirmed: "\(door) didn't confirm `\(name)`, so it may not have arrived. It's kept on your Mac."
        }
    }

    static func short(_ files: [String: CarriedFile]) -> String {
        var (withheld, unconfirmed) = ([String](), [String]())
        for (door, file) in files.sorted(by: { $0.key < $1.key }) {
            switch file {
            case .went, .smaller, .stays: continue
            case .withheld: withheld.append(door)
            case .unconfirmed: unconfirmed.append(door)
            }
        }
        return (withheld.isEmpty ? "" : ", but not the file on " + withheld.joined(separator: " and "))
            + (unconfirmed.isEmpty ? "" : ", and whether the file arrived on " + unconfirmed.joined(separator: " and ") + " is unconfirmed")
    }
}
