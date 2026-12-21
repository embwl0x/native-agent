import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `TurnProgram+Recovery.swift` | Validate the saved turn log and pair starts with calls and results since the last resume |

extension TurnProgram {
    typealias Round = (ordinal: Int, ids: [String], used: Set<Int>, held: JSONValue?)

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

    static func start(_ identity: String, effect: inout [String: JSONValue]) -> [String: JSONValue] {
        var start: [String: JSONValue] = ["id": .string(identity)]
        if effect["effect"] == .string("app") {
            start["startedAt"] = .string(NativeTimestampFormat.fractionalZulu(Date()))
            effect["invocationID"] = .string(UUID().uuidString)
            start["invocationID"] = effect["invocationID"]
            start["held"] = effect["held"]
        }
        return start
    }

    struct Recovery {
        private var named: [String: JSONValue] = [:]
        private var open: [String: (index: Int, call: StartedCall?)] = [:]
        private(set) var heldStarts: [StartedCall] = []

        var hasOpenStart: Bool { !open.isEmpty }
        var uncertain: [StartedCall] { open.values.sorted { $0.index > $1.index }.compactMap { $0.call } }

        mutating func remember(_ calls: [JSONValue], round: Round) {
            for (at, call) in calls.enumerated() where round.ids.indices.contains(at) {
                named[TurnProgram.callIdentity(round, at)] = call
            }
        }

        mutating func started(_ identity: String, start: [String: JSONValue], at index: Int, authored: JSONValue?) {
            guard identity.hasPrefix("model.call:") || identity.hasPrefix("app:") else { return }
            open[identity] = (index, nil)
            guard let call = (authored ?? named[identity])?.objectValue,
                  let name = (call["name"] ?? call["tool"])?.stringValue, let input = call["input"]?.objectValue else { return }
            let started = StartedCall(id: call["id"]?.nonblankString, name: name, input: input,
                startedAt: start["startedAt"]?.stringValue.flatMap(TurnTraceEvent.parseISO8601),
                invocationID: start["invocationID"]?.nonblankString, held: start["held"]?.nonblankString)
            open[identity] = (index, started)
            if started.held != nil, !AppToolExecutor.isTurnPlanCall(name, input: .object(input)) { heldStarts.append(started) }
        }

        mutating func receive(_ event: [String: JSONValue], round: Round?) {
            switch event["type"] {
            case .string("model"), .string("observation"), .string("provider_failure"):
                open = open.filter { !$0.key.hasPrefix("model.call:") }
            case .string("result"):
                if let round, case .int(let at)? = event["index"], round.ids.indices.contains(Int(at)) {
                    open[TurnProgram.callIdentity(round, Int(at))] = nil
                } else if event["index"] == nil, case .string(let id)? = event["id"] {
                    open["app:" + id] = nil
                }
            case .string("resumed"):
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
            guard let entry = row.objectValue, ["event", "start", "streamed", "arrival"].count(where: { entry[$0] != nil }) == 1,
                  entry["event"].map({ Self.isValidSavedEvent($0, opening: index == 0) }) == true
                    || entry["start"]?.objectValue?["id"]?.stringValue?.isEmpty == false
                    || entry["streamed"]?.stringValue != nil || entry["arrival"]?.objectValue != nil else {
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
