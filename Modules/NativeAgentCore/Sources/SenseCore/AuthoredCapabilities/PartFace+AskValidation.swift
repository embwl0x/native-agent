import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFace+AskValidation.swift` | An ask's validation: a row's {label, tell?} that holds no control, a canvas item's {tell?, label?} named by its id, label or text, tell at most 2 KB, at most 40 asking items a canvas, its unknown keys, label and tell each a fault of its own at its path |

extension PartFace {
    static func walkRowAsk(_ value: JSONValue, control: Bool, at path: Path, teach: String, _ faults: Faults) {
        for (key, problem) in askProblems(value, needsLabel: true) {
            faults.add(key.map { path["ask"][$0] } ?? path["ask"], problem, teach: teach)
        }
        if control {
            faults.add(path["control"], "This row asks and holds a control; a row is one or the other, so give the ask a row of its own.",
                       teach: teach)
        }
    }

    static func askProblems(_ value: JSONValue, needsLabel: Bool) -> [(key: String?, words: String)] {
        guard let ask = value.objectValue else {
            return [(nil, needsLabel ? "is {label, tell?}: label is the button's words, tell any small JSON value your turn is told when the user taps it."
                : "is {tell?, label?}: tell is any small JSON value your turn is told when the user taps the item, label its name for the tap.")]
        }
        var problems: [(key: String?, words: String)] = Set(ask.keys).subtracting(["label", "tell"]).sorted().map {
            (key: $0, words: "is not a field of an ask, which holds only label and tell.")
        }
        if let label = ask["label"] {
            let words = label.stringValue ?? ""
            if words.trimmingCharacters(in: .whitespaces).isEmpty || words.count > Ask.labelLimit || words.contains(where: \.isNewline) {
                problems.append((key: "label", words: "is one nonempty line of at most \(Ask.labelLimit) characters."))
            }
        } else if needsLabel {
            problems.append((key: "label", words: "is required: the button's words, one line of at most \(Ask.labelLimit) characters."))
        }
        if let tell = ask["tell"], (try? tell.serializedData(pretty: false)).map({ $0.count <= Ask.tellLimit }) != true {
            problems.append((key: "tell", words: "is at most \(Ask.tellLimit) bytes of JSON once written out; keep what the tap means small "
                + "and read the rest in your turn."))
        }
        return problems
    }

    static func canvasAskProblem(_ item: [String: JSONValue], tally: inout CanvasTally) -> String? {
        guard item["ask"] != nil else { return nil }
        tally.asks += 1
        guard item["id"] != nil || item["label"] != nil || item["text"] != nil else {
            return " asks, so it carries an id or a label: the name your turn is told when the user taps it."
        }
        return nil
    }
}
