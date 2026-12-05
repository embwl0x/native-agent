import Foundation
// Blueprint: | `ContextCompiledSource.swift` | Compiled context source and its health |

public struct ContextCompiledSource: Codable, Equatable, Sendable {
    public let descriptor: ContextSourceDescriptor
    public let sourceHash: String
    public let atoms: [ContextAtomDraft]

    public init(
        descriptor: ContextSourceDescriptor,
        sourceHash: String,
        atoms: [ContextAtomDraft]
    ) {
        self.descriptor = descriptor
        self.sourceHash = sourceHash
        self.atoms = atoms
    }
}
