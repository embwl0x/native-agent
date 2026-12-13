import Foundation
// Blueprint: | `ChatToolInvocation.swift` | `ChatToolInvocation`: explicit tool-operation state with owner-declared parts |

public struct ChatToolInvocation: Sendable {
    private var parts: [ObjectIdentifier: any Sendable] = [:]

    public init() {}

    package var reportCommittedID: (@Sendable (_ tool: String, _ id: String) -> Void)? {
        get { self[CommittedIDPart.self] }
        set { self[CommittedIDPart.self] = newValue }
    }

    package subscript<Part: ToolInvocationPart>(_ part: Part.Type) -> Part.Value {
        get { parts[ObjectIdentifier(part)] as? Part.Value ?? Part.unset }
        set { parts[ObjectIdentifier(part)] = newValue }
    }
}

private enum CommittedIDPart: ToolInvocationPart {
    static let unset: (@Sendable (String, String) -> Void)? = nil
}

package protocol ToolInvocationPart {
    associatedtype Value: Sendable
    static var unset: Value { get }
}
