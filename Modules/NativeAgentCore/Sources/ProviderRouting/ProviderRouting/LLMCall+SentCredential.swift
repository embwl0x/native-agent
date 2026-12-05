import NativeAgentCore
// Blueprint: | `LLMCall+SentCredential.swift` | Call-owned slot for credential evidence |

private enum SentCredentialPart: LLMCallPart { static let unset: SentCredential? = nil }
extension LLMCall {
    public var sentCredential: SentCredential? {
        get { self[SentCredentialPart.self] }
        set { self[SentCredentialPart.self] = newValue }
    }
}
