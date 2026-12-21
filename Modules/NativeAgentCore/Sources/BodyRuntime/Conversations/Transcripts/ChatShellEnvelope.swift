import Foundation
import NativeAgentShared
import SenseCore
// Blueprint: | `ChatShellEnvelope.swift` | Project message provenance and bridge routing metadata |

public enum ChatShellEnvelope {
    public static func isEnvelope(_ content: String, envelope: ChatMessageOriginMetadata?) -> Bool {
        if let envelope {
            guard let agent = envelope.agent, ["codex", "claude", "omp"].contains(agent),
                  envelope.surface == agent + "-bridge" else { return false }
        }
        return DelegatedReplyEnvelope(content).isHistorical
    }
}
