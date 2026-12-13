import Foundation
// Blueprint: | `ContextCompiledSource.swift` | Compiled descriptor, content hash and atoms. See `ContextStoredSource` for source health |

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
