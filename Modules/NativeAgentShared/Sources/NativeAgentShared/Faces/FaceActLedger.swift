import Foundation
// Blueprint: | `FaceActLedger.swift` | What became of each act a window or phone pressed, by the id made at the press: still running, or its own outcome; an id it holds is handed back and never admitted twice; this process's record only, the oldest ended ones leave first |

public struct FaceActLedger<Outcome: Sendable>: Sendable {
    public enum Entry: Sendable {
        case running(since: Date)
        case ended(Outcome)
    }

    private var entries: [UUID: Entry] = [:]
    private var order: [UUID] = []

    public init() {}

    public subscript(_ id: UUID) -> Entry? { entries[id] }

    public mutating func admit(_ id: UUID) -> Entry? {
        if let entry = entries[id] { return entry }
        order.append(id)
        entries[id] = .running(since: Date())
        if order.count > 200, let oldest = order.firstIndex(where: { if case .ended? = entries[$0] { true } else { false } }) {
            entries[order.remove(at: oldest)] = nil
        }
        return nil
    }

    public mutating func resume(_ id: UUID) {
        if entries[id] != nil { entries[id] = .running(since: Date()) }
    }

    public mutating func end(_ id: UUID, _ outcome: Outcome) {
        if entries[id] != nil { entries[id] = .ended(outcome) }
    }
}

extension FaceActOutcome {
    public static func underWay(since: Date) -> Self {
        .init(words: "Still under way, since \(since.formatted(date: .omitted, time: .shortened)).", effects: .unknown)
    }
}
