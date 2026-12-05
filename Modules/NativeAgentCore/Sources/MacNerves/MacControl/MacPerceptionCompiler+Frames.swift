import DeskCore
import PersistenceCore
// Blueprint: | `MacPerceptionCompiler+Frames.swift` | Compile redacted snapshot text by AX path |

public extension MacPerceptionCompiler {
    static func redactedNodeTextMap(_ snapshot: MacAXTreeSnapshot) -> [[Int]: JSONValue] {
        let secretContext = MacScreenViewTextRedaction.nodeSecretContext(snapshot.nodes)
        var out: [[Int]: JSONValue] = [:]
        for node in snapshot.nodes {
            guard let text = node.attributes.title ?? node.attributes.value else { continue }
            if node.attributes.title == nil, MacScreenViewBuilder.isSecretField(
                role: node.attributes.role,
                subrole: node.attributes.subrole,
                label: node.attributes.title
            ) {
                out[node.path] = MacInjectionResultRedaction.redactedSecret(text)
                continue
            }
            out[node.path] = MacScreenViewTextRedaction.redactedNodeString(
                text,
                valueChars: affordanceValueChars,
                frame: node.attributes.frame,
                // A node’s title captions its value, but title text cannot caption itself.
                under: node.attributes.title == text ? nil : node.attributes.title,
                enclosing: MacScreenViewTextRedaction.enclosingKinds(
                    forNodeAt: node.attributes.frame,
                    path: node.path,
                    among: secretContext.enclosingCaptions
                ),
                context: secretContext
            )
        }
        return out
    }
}
