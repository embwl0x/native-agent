// Blueprint: | `LLMStreamCallInput.swift` | Input for a structured model stream |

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
