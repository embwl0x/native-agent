import NativeAgentCore
import PersistenceCore
// Blueprint: | `DeskReview.swift` | Acknowledged evidence boundary on a Desk note, scoped to the work and build that examined it |

public struct DeskReview: Equatable, Sendable {
    package let kind: String
    package let scope: String
    package let through: Int64
    package let anchor: String

    package init(kind: String, scope: String, through: Int64, anchor: String) {
        self.kind = kind
        self.scope = scope
        self.through = through
        self.anchor = anchor
    }

    init?(json: JSONValue) {
        guard let fields = json.objectValue, let kind = fields["kind"]?.stringValue, Self.accepts(kind),
              let scope = fields["scope"]?.stringValue, scope.count == 64,
              case .int(let through)? = fields["through"], through > 0,
              let anchor = fields["anchor"]?.stringValue, anchor.count == 64 else { return nil }
        self.init(kind: kind, scope: scope, through: through, anchor: anchor)
    }

    var json: JSONValue {
        .object(["kind": .string(kind), "scope": .string(scope), "through": .int(through), "anchor": .string(anchor)])
    }

    package static func accepts(_ kind: String) -> Bool {
        !kind.isEmpty && kind.utf8.count <= 100 && kind.utf8.allSatisfy {
            (97...122).contains($0) || (65...90).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0)
        }
    }

    package static func scope(of item: DeskItem, build: String) throws -> String {
        let assignment = item.step.map { step -> JSONValue in
            var fields = step.fields
            fields["clockStart"] = nil
            fields["scheduledJobID"] = nil
            if case .at? = MyQueue.When(step.when) { fields["when"] = nil }
            if let trigger = step.causalWait?.trigger {
                switch trigger {
                case .at: fields["causalWait"] = nil
                case .desk, .happening: fields["causalWait"] = trigger.json
                }
            }
            return .object(fields)
        }
        return try JSONValue.object([
            "build": .string(build), "handle": .string(item.handle), "opened": .string(item.openedAt),
            "title": .string(item.title), "summary": item.summary.map(JSONValue.string) ?? .null,
            "step": assignment ?? .null,
            "assignee": item.assignee.map(JSONValue.string) ?? .null
        ]).serializedSHA256()
    }
}

extension DeskStore {
    package func noteReview(_ review: DeskReview, on handle: String, revision: String, text: String) async throws -> DeskOp {
        try await appendValidated(DeskOp(handle: handle, body: .appendNote(text: text, author: "agent", review: review)),
                                  reviewedAtRevision: revision)
    }
}
