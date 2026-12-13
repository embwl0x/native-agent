// Blueprint: | `AgentPeerTransport.swift` | Canonical contact transport vocabulary shared by contact storage and checked security effect profiling |
public enum AgentPeerTransport: String, Codable, Sendable {
    case a2a
    case nativeAgent
    case desktop
    case mcpHost
    case acp
    case grokBot
    case desktopChat
}
