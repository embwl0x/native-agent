import Foundation
// Blueprint: | `MakeRegistration.swift` | Artifact registration input and origin |

/// Native receipts admitted for one registration operation. Parts cannot supply this evidence in their input.
public struct MakeRegistration: Sendable {
    public let generatedImagePaths: Set<String>
    public init(generatedImagePaths: Set<String>) { self.generatedImagePaths = generatedImagePaths }
}
