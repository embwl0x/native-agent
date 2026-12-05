import PersistenceCore
import NativeAgentShared
// Blueprint: | `PartFace+SecretStatus.swift` | Projects protected field status from the keyring |

extension PartFace {
    func readingSecretStatus(page: String) throws -> Self {
        var result = self
        result.sections = try sections.map { section in
            var section = section
            if var block = section.block, block.protected == true,
               let receiver = block.receiver, receiver.hasPrefix("keyring:") {
                let name = String(receiver.dropFirst("keyring:".count))
                guard Keyring.validName(name) else { throw PartCallError(code: "bad_face", message: "The keyring receiver has an invalid name.") }
                block.secretSet = try Keyring.entry(name) != nil
                block.secretPage = page
                section.block = block
            }
            return section
        }
        return result
    }
}
