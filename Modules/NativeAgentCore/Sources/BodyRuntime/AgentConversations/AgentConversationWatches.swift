// Blueprint: | `AgentConversationWatches.swift` | Begin and end process-local desktop reply watches. |

/// A desktop reply watch exists only while its owning process runs, so restart cannot leave a thread waiting on nothing.
public enum AgentConversationWatches {
    public static func begin(row: String, operation: String) { AgentConversationRunning.shared.beginWatch(row + ":" + operation) }
    public static func end(row: String, operation: String) { AgentConversationRunning.shared.endWatch(row + ":" + operation) }
}
