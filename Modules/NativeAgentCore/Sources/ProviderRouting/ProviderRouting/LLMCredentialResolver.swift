import Foundation
import PersistenceCore
// Blueprint: | `LLMCredentialResolver.swift` | Checked provider API-key configuration and Keychain references |

/// One credential source per API-key provider: the Keychain reference Settings saves into `<dataRoot>/providers/<providerConfigFile>`. No environment
/// variable and no other provider's file (the Codex CLI's `auth.json`) is consulted — a key that is not there is `nil`, and the caller fails with
/// `notConfigured` naming the provider.
public enum LLMCredentialResolver {
    /// Missing configuration is distinct from unreadable configuration or a broken Keychain reference. Execution consumes this checked boundary.
    public static func checkedAPIKey(providerConfigFile: String, dataRoot: URL) throws -> String? {
        let path = dataRoot.appendingPathComponent("providers/\(providerConfigFile)")
        do {
            let data: Data
            do { data = try Data(contentsOf: path) }
            catch CocoaError.fileReadNoSuchFile { return nil }
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard object["api_key"] == nil else {
                throw ProviderFailure.Diagnostic(cause: .routingUnavailable,
                    detail: "This provider has plaintext API-key bytes instead of a Keychain reference. Save the key in Providers to repair its storage.")
            }
            return try checkedAPIKey(providerConfigObject: object)
        } catch {
            throw ProviderFailure.Diagnostic(cause: .routingUnavailable,
                detail: "\(path.path): \(ProviderFailure.diagnosticDescription(error))")
        }
    }

    public static func checkedAPIKey(providerConfigObject: [String: Any]?) throws -> String? {
        guard let object = providerConfigObject else { return nil }
        if let value = object[ProviderAPIKeyStore.referenceField] {
            guard let reference = value as? String else { throw CocoaError(.fileReadCorruptFile) }
            guard let key = try ProviderAPIKeyStore.read(reference) else {
                throw ProviderFailure.Diagnostic(cause: .routingUnavailable, detail: "Referenced provider Keychain item is missing.")
            }
            return key
        }
        if let value = object["api_key"], !(value is String) { throw CocoaError(.fileReadCorruptFile) }
        let key = (object["api_key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return key?.isEmpty == false ? key : nil
    }

}
