import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `MacInjectionResultRedaction.swift` | Mask returned secret values recursively |

/// Echoed secrets are redacted at the source and every downstream result-preview boundary.
public enum MacInjectionResultRedaction {
    /// Result keys that can echo an injected secret back. Deliberately the value-bearing names only: counts, digests, roles, and frames are safe.
    public static let secretResultKeys: Set<String> = ["value", "text"]

    public static func redactedSecret(_ secret: String) -> JSONValue {
        .object([
            "redacted": .bool(true),
            "character_count": .int(Int64(secret.count)),
            "sha256": .string(SHA256Hex.of(utf8: secret)),
        ])
    }

    /// Idempotently walk injection results so already-redacted objects survive downstream boundaries.
    public static func redacted(tool: String, result: JSONValue, turn: Turn?, catalog: [String: AppActionBinding]? = nil) -> JSONValue {
        guard MacInjectionToolNames.isInjectionTool(tool)
            || MacInjectionArgRedaction.carriesSecretArgs(tool: tool, turn: turn, catalog: catalog) else { return result }
        return walk(result)
    }

    private static func walk(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let object):
            var out: [String: JSONValue] = [:]
            for (key, item) in object {
                if secretResultKeys.contains(key.lowercased()), case .string(let secret) = item {
                    out[key] = redactedSecret(secret)
                } else {
                    out[key] = walk(item)
                }
            }
            return .object(out)
        case .array(let items):
            return .array(items.map(walk))
        default:
            return value
        }
    }
}
