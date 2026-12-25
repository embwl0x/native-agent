import Foundation
// Blueprint: | `MakeRegistration.swift` | Pictures an image run just made, by path, each with what it was made from |

public struct MakeRegistration: Sendable {
    public let generated: [String: MakeStudio.Making]
    public init(generated: [String: MakeStudio.Making]) { self.generated = generated }
}
