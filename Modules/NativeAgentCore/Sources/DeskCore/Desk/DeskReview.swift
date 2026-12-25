import NativeAgentCore
import PersistenceCore
// Blueprint: | `DeskReview.swift` | The review boundary a saved Desk note carries, kept so the note loads and writes back whole |

public struct DeskReview: Equatable, Sendable {
    let kind: String
    let scope: String
    let through: Int64
    let anchor: String

    init?(json: JSONValue) {
        guard let fields = json.objectValue, let kind = fields["kind"]?.stringValue, Self.accepts(kind),
              let scope = fields["scope"]?.stringValue, scope.count == 64,
              case .int(let through)? = fields["through"], through > 0,
              let anchor = fields["anchor"]?.stringValue, anchor.count == 64 else { return nil }
        (self.kind, self.scope, self.through, self.anchor) = (kind, scope, through, anchor)
    }

    var json: JSONValue {
        .object(["kind": .string(kind), "scope": .string(scope), "through": .int(through), "anchor": .string(anchor)])
    }

    private static func accepts(_ kind: String) -> Bool {
        !kind.isEmpty && kind.utf8.count <= 100 && kind.utf8.allSatisfy {
            (97...122).contains($0) || (65...90).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0)
        }
    }
}
