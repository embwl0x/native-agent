import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PersonaEngine+DocumentKinds.swift` | The kinds of the self's documents the door reads and writes, the append's trim and the derived persona change |


extension PersonaEngine {

    package static let personaWriteKinds = ["soul", "voice", "growth", "agents"]
    package static let memoryOwnedUserDocMessage =
        "USER's facts are generated from pinned memories; use app memory.commit or memory proposal actions for durable user facts."

    package static func canonicalizeKind(_ kind: String) -> String {
        (kind)
            .precomposedStringWithCompatibilityMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    package static let personaReadKinds = ["soul", "user", "voice", "growth", "agents"]

    func publishDerivedPersonaChange(_ target: URL, reason: String) async {
        await DerivedStateInvalidationCenter.shared.publish(DerivedSourceChange(
            namespace: "persona",
            stableID: target.lastPathComponent,
            operation: .changed,
            canonicalLocator: target.path,
            reason: reason
        ))
    }

    package static func rstrip(_ s: String) -> String {
        var scalars = Array(s.unicodeScalars)
        while let last = scalars.last, CharacterSet.whitespacesAndNewlines.contains(last) {
            scalars.removeLast()
        }
        return String(String.UnicodeScalarView(scalars))
    }
}
