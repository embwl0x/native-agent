import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `TurnProgram+Recovery.swift` | Validate the saved turn log and pair starts with calls and results across resumes |

extension TurnProgram {
    typealias Round = (ordinal: Int, step: Int, ids: [String], used: Set<Int>, held: [JSONValue?])

    struct StartedCall: Sendable {
        let id: String?
        let name: String
        let input: [String: JSONValue]
        let startedAt: Date?
        var invocationID: String?
        let held: String?
    }

    static func callIdentity(_ round: Round, _ at: Int) -> String {
        round.ids[at].isEmpty ? "app:\(round.ordinal):\(at)" : "app:" + round.ids[at]
    }

    struct Recovery {
        static func consume(_ identity: String, start: [String: JSONValue], queue: inout [Queued]) -> Queued? {
            let step = start["step"]?.exactIntegerValue
            let slot = queue.firstIndex { item in
                guard step == nil || step == item.step else { return false }
                if item.identity == identity { return true }
                if case .model = item.effect { return identity.hasPrefix("model.call:") }
                if step != nil { return false }
                if case .app = item.effect { return false }
                return identity.hasPrefix(item.effect.name + ":")
            }
            guard let slot else {
                queue.removeAll { item in
                    if step == nil, case .model = item.effect { return false }
                    return item.step < (step ?? Int.max)
                }
                return nil
            }
            let item = queue[slot]
            queue.removeFirst(slot + 1)
            return item
        }

        static func pendingFrom(_ log: [JSONValue]) -> Int {
            for index in log.indices.reversed() {
                guard let row = log[index].objectValue else { continue }
                if row["start"] != nil { return index + 1 }
                if let event = row["event"], event.objectValue?["type"] != .string("result") { return index }
            }
            return 0
        }

        private var missingReceipts: [String: (index: Int, call: StartedCall)] = [:]
        private var named: [String: JSONValue] = [:]
        private var open: [String: (index: Int, identity: String, call: StartedCall?)] = [:]
        private(set) var heldStarts: [StartedCall] = []

        func resume(_ queue: inout [Queued]) -> Bool {
            guard !open.isEmpty || queue.contains(where: { if case .app = $0.effect { true } else { false } }) else { return false }
            queue.removeAll()
            return true
        }
        var uncertain: [StartedCall] {
            let unresolved = open.values.compactMap { item in item.call.map { (index: item.index, call: $0) } }
            return (unresolved + Array(missingReceipts.values)).sorted { $0.index > $1.index }.map(\.call)
        }

        mutating func remember(_ calls: [JSONValue], round: Round) {
            for (at, call) in calls.enumerated() where round.ids.indices.contains(at) {
                named[TurnProgram.callIdentity(round, at)] = call
            }
        }

        mutating func started(_ identity: String, start: [String: JSONValue], at index: Int, authored: JSONValue?) {
            guard identity.hasPrefix("model.call:") || identity.hasPrefix("app:") else { return }
            let key = start["invocationID"]?.nonblankString ?? identity
            open[key] = (index, identity, nil)
            guard start["transcript"] != .bool(false), let call = (start["call"] ?? authored ?? named[identity])?.objectValue,
                  let name = (call["name"] ?? call["tool"])?.stringValue, let input = call["input"]?.objectValue else { return }
            let started = StartedCall(id: call["id"]?.nonblankString, name: name, input: input,
                startedAt: start["startedAt"]?.stringValue.flatMap(TurnTraceEvent.parseISO8601),
                invocationID: start["invocationID"]?.nonblankString, held: start["held"]?.nonblankString)
            open[key] = (index, identity, started)
            if started.held != nil { heldStarts.append(started) }
        }

        mutating func receive(_ event: [String: JSONValue], row: [String: JSONValue], round: Round?, queue: inout [Queued]) {
            switch event["type"] {
            case .string("model"), .string("observation"), .string("provider_failure"):
                if !open.keys.contains(where: { $0.hasPrefix("model.call:") }),
                   let request = queue.firstIndex(where: { if case .model = $0.effect { true } else { false } }) {
                    queue.removeFirst(request + 1)
                }
                open = open.filter { !$0.key.hasPrefix("model.call:") }
            case .string("result"):
                if let invocation = row["invocationID"]?.nonblankString {
                    let item = open.removeValue(forKey: invocation)
                    if row["unconfirmed"] != .bool(true) {
                        missingReceipts[invocation] = nil
                    } else if let item, let call = item.call {
                        missingReceipts[invocation] = (item.index, call)
                    }
                } else if let round, case .int(let at)? = event["index"], round.ids.indices.contains(Int(at)) {
                    let identity = TurnProgram.callIdentity(round, Int(at))
                    open = open.filter { $0.value.identity != identity }
                } else if event["index"] == nil, case .string(let id)? = event["id"] {
                    open = open.filter { $0.value.identity != "app:" + id }
                }
            case .string("resumed"):
                queue.removeAll()
                for (key, item) in open {
                    if let call = item.call, call.invocationID != nil { missingReceipts[key] = (item.index, call) }
                }
                open.removeAll()
                named.removeAll()
            default: break
            }
        }
    }

    func validateLog() throws {
        guard log.first?.objectValue?["event"]?.objectValue?["type"] == .string("message") else {
            throw PersistenceCoreError.ioFailure("The turn could not resume because its saved log has no opening message.")
        }
        for (index, row) in log.enumerated() {
            guard let entry = row.objectValue, ["event", "start", "streamed", "arrival", "shown", "keptEnd"].count(where: { entry[$0] != nil }) == 1,
                  entry["event"].map({ Self.isValidSavedEvent($0, opening: index == 0) }) == true
                    || entry["start"]?.objectValue?["id"]?.stringValue?.isEmpty == false
                    || entry["keptEnd"]?.exactIntegerValue != nil
                    || entry["streamed"]?.stringValue != nil || entry["arrival"]?.objectValue != nil || entry["shown"]?.objectValue != nil else {
                throw PersistenceCoreError.ioFailure("The turn could not resume because row \(index + 1) of its saved log is invalid.")
            }
        }
    }

    private static func isValidSavedEvent(_ value: JSONValue, opening: Bool) -> Bool {
        guard let event = value.objectValue else { return false }
        switch event["type"] {
        case .string("message"):
            return opening && event["text"]?.stringValue != nil
        case .string("model"):
            guard let calls = event["calls"]?.arrayValue else { return false }
            return calls.enumerated().allSatisfy { position, call in
                guard let fields = call.objectValue, fields["tool"] == nil,
                      fields["name"]?.stringValue != nil, fields["input"]?.objectValue != nil else { return false }
                return fields["id"]?.stringValue?.isEmpty == false || fields["index"] == .int(Int64(position))
            }
        case .string("observation"), .string("provider_failure"), .string("resumed"):
            return event["text"]?.stringValue != nil
        case .string("result"):
            return true
        default:
            return false
        }
    }
}
