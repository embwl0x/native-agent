import Foundation
import PersistenceCore
// Blueprint: | `AskedWait.swift` | `AskedWait`: how long a call asked to wait, taken as the longest there is when it asked for more, which its answer says in `wait_detail` |

struct AskedWait: Sendable {
    let seconds: Int
    private let said: String?

    init?(_ given: JSONValue?, least: Int, longest: Int) {
        guard case .int(let asked)? = given, asked >= Int64(least) else { return nil }
        seconds = Int(min(asked, Int64(longest)))
        said = asked > Int64(longest) ? "wait_seconds \(asked) was taken as \(longest), the longest there is." : nil
    }

    func telling(_ answer: JSONValue) -> JSONValue {
        guard let said, case .object(var fields) = answer else { return answer }
        fields["wait_detail"] = .string([said, fields["wait_detail"]?.stringValue].compactMap { $0 }.joined(separator: " "))
        return .object(fields)
    }
}
