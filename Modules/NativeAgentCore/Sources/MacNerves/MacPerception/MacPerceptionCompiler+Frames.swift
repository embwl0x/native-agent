import DeskCore
import PersistenceCore
// Blueprint: | `MacPerceptionCompiler+Frames.swift` | Compile redacted snapshot text by AX path |

public extension MacPerceptionCompiler {
    static func redactedNodeTextMap(_ snapshot: MacAXTreeSnapshot) -> [[Int]: JSONValue] {
        let secretContext = MacScreenViewTextRedaction.nodeSecretContext(snapshot.nodes)
        var out: [[Int]: JSONValue] = [:]
        for node in snapshot.nodes {
            if let title = node.attributes.title {
                out[node.path] = MacScreenViewTextRedaction.redactedLegendString(
                    title, valueChars: affordanceValueChars, caption: secretContext.caption(for: title, of: node)
                )
            } else {
                out[node.path] = MacScreenViewTextRedaction.redactedNodeValue(
                    node.attributes, valueChars: affordanceValueChars, caption: secretContext.caption(at: node.path)
                )
            }
        }
        return out
    }
}
