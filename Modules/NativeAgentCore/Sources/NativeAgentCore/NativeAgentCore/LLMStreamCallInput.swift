// Blueprint: | `LLMStreamCallInput.swift` | Input for a structured model stream |

/// A call's input while it streams, before the call is whole: who is called and how much is written. Movement only, never a call to run.
public struct LLMStreamCallInput: Sendable, Equatable {
    public static let headLimit = 256
    public let name: String
    public let head: String
    public let bytes: Int

    public init(name: String, input: some Collection<UInt8>) {
        self.name = name
        head = String(decoding: input.prefix(Self.headLimit), as: UTF8.self)
        bytes = input.count
    }
}
