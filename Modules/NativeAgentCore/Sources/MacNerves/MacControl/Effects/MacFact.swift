// Blueprint: | `MacFact.swift` | `MacFact`: one thing read of an app: there with its value, read and not there, or not read; only two that were both read can differ |

enum MacFact<Value: Equatable & Sendable>: Equatable, Sendable {
    case present(Value), absent, unread

    init(_ read: () throws -> Value?) {
        do { self = try read().map(Self.present) ?? .absent } catch { self = .unread }
    }

    init(known value: Value?) { self = value.map(Self.present) ?? .unread }

    init(first listed: [Value]?) { self = listed.map { $0.first.map(Self.present) ?? .absent } ?? .unread }

    var value: Value? {
        if case .present(let value) = self { return value }
        return nil
    }

    func differs(from before: Self) -> Bool { self != .unread && before != .unread && self != before }
}
