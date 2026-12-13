import Foundation
// Blueprint: | `MakeRegistration.swift` | Artifact registration input and origin |

public struct MakeRegistration: Sendable {
    public let generatedImagePaths: Set<String>
    public init(generatedImagePaths: Set<String>) { self.generatedImagePaths = generatedImagePaths }
}
