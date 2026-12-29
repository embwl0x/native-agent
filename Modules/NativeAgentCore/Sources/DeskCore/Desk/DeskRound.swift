import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DeskRound.swift` | How the last round of a piece of work ended (it made something, it looked fresh at what stands and found it not there yet, it landed nothing, what it set going is still running, the user stopped it) or that the work was handed back since, when, the newest thing it left, what an own thing last left, the outputs the work promised that its rounds have made and which revision of each a later round has looked at; a stop stays until it is handed back |

public struct DeskRound: Sendable, Equatable {
    public enum Outcome: String, Sendable { case made, looked, nothing, behind, stopped, resumed }

    package let outcome: Outcome
    package let newest: String?
    package let behind: String?
    package let left: DeskLeft?
    package let outputs: [String]
    package let outputAnswers: [String]?
    package let seen: [DeskThing]
    package let quietTurn: String?
    package let reads: [DeskThing]
    package internal(set) var at: String

    package init(_ outcome: Outcome, newest: String? = nil, behind: String? = nil, left: DeskLeft? = nil, outputs: [String] = [], seen: [DeskThing] = [],
                 at: String = "", outputAnswers: [String]? = nil, quietTurn: String? = nil, reads: [DeskThing] = []) {
        self.outcome = outcome
        self.newest = newest
        self.behind = behind
        self.left = left
        self.outputs = outputs
        self.outputAnswers = outputAnswers
        self.seen = seen
        self.quietTurn = outcome == .nothing && behind == nil ? quietTurn : nil
        self.reads = self.quietTurn == nil ? [] : reads
        self.at = at
    }

    init?(_ value: JSONValue) {
        guard let fields = value.objectValue, let outcome = fields["outcome"]?.stringValue.flatMap(Outcome.init(rawValue:)),
              DeskJSON.optionalStringsAreValid(fields, keys: ["newest", "behind", "at", "quietTurn"]),
              let outputs = DeskJSON.strings(fields["outputs"]) else { return nil }
        self.init(outcome, newest: fields["newest"]?.stringValue, behind: fields["behind"]?.stringValue, left: fields["left"].flatMap(DeskLeft.init),
                  outputs: outputs, seen: (fields["seen"]?.arrayValue ?? []).compactMap { DeskThing($0) }, at: fields["at"]?.stringValue ?? "",
                  outputAnswers: DeskJSON.strings(fields["outputAnswers"], defaultWhenAbsent: false),
                  quietTurn: fields["quietTurn"]?.nonblankString, reads: (fields["reads"]?.arrayValue ?? []).compactMap { DeskThing($0) })
    }

    var json: JSONValue {
        var fields: [String: JSONValue] = ["outcome": .string(outcome.rawValue)]
        DeskJSON.put(("newest", newest), ("behind", behind), ("at", at), in: &fields)
        fields["left"] = left?.json
        fields["quietTurn"] = quietTurn.map(JSONValue.string)
        if !reads.isEmpty { fields["reads"] = .array(reads.map(\.json)) }
        if !outputs.isEmpty { fields["outputs"] = .array(outputs.map(JSONValue.string)) }
        if let outputAnswers { fields["outputAnswers"] = .array(outputAnswers.map(JSONValue.string)) }
        if !seen.isEmpty { fields["seen"] = .array(seen.map(\.json)) }
        return .object(fields)
    }

    package var owed: [String] { outputs.isEmpty ? [newest].compactMap { $0 }.filter(DeskThing.isPlace) : outputs }
    package func stopped() -> DeskRound { DeskRound(.stopped, newest: newest, left: left, outputs: outputs, seen: seen) }

    func ended(at stamp: String, after previous: DeskRound?) -> DeskRound {
        let last = newest ?? previous?.newest
        var answers = previous?.outputs.isEmpty == false ? previous?.outputAnswers : []
        if !outputs.isEmpty {
            if let answer = left?.answer {
                if answers?.contains(answer) == false { answers?.append(answer) }
            } else { answers = nil }
        }
        if answers?.isEmpty == true { answers = nil }
        var left = left ?? previous?.left
        if left?.kind == .made, let finding = previous?.left, finding.kind != .made {
            left = finding
            left?.at = stamp
        }
        if left?.at.isEmpty == true { left?.at = stamp }
        let made = (previous?.outputs ?? []) + outputs.filter { previous?.outputs.contains($0) != true }
        let written = (outputs + [newest].compactMap { $0 }).map { DeskThing($0) }
        let remade = Set(written + seen.filter(\.changed).map(\.checkSubject))
        let stood = (previous?.seen ?? []).filter { !remade.contains($0.checkSubject) }
        var distinct = Set<DeskThing>()
        let looked = (stood + seen.filter { !$0.changed }).reversed().filter { thing in
            var identity = thing
            identity.readAct = nil
            return distinct.insert(identity).inserted
        }.reversed()
        if let previous, previous.outcome == .stopped, outcome != .stopped, outcome != .resumed {
            return DeskRound(.stopped, newest: last, behind: previous.behind, left: left, outputs: made, seen: Array(looked), at: previous.at, outputAnswers: answers)
        }
        return DeskRound(outcome, newest: last, behind: behind, left: left, outputs: made, seen: Array(looked), at: stamp, outputAnswers: answers,
                         quietTurn: quietTurn, reads: reads)
    }
}
