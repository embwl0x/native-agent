import PersistenceCore
// Blueprint: | `Parts+Returns.swift` | What an ability's verbs say they return, checked against the part's own fixtures when it is saved |

extension Parts {
    static func returnsProblem(_ answers: JSONValue?, cases: [JSONValue]) throws -> String? {
        let kinds = try AppActions.kinds
        for (verb, entry) in (answers?.objectValue ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let returns = entry.objectValue?["returns"] else { continue }
            guard let form = AnswerForm.parsed(returns, kinds: { kinds[$0] }) else {
                return "answers.\(verb).returns takes {field: str, int, num, bool, any or a kind}, a one-row list of those, or a kind: "
                    + kinds.keys.sorted().joined(separator: ", ") + "."
            }
            for (index, given) in cases.enumerated() {
                guard let fixture = given.objectValue, fixture["input"]?.objectValue?["verb"] == .string(verb), let expected = fixture["expected"],
                      let problem = form.problem(expected) else { continue }
                return "Fixture \(index + 1) of \(verb) does not return what answers.\(verb).returns says: \(problem)."
            }
        }
        return nil
    }
}
