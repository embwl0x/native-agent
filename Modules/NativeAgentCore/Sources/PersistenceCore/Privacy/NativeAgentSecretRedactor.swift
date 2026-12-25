import NativeAgentShared
import Foundation
// Blueprint: | `NativeAgentSecretRedactor.swift` | Canonical credential recognition and redaction. |

public enum NativeAgentSecretRedactor {
    public static func redactText(_ value: String) -> String {
        return TurnSecretRedactor.redactText(value, patterns: TurnSecretRedactor.credentialPatterns, replacement: digestReplacement)
    }

    public static func redactText(_ value: String, replacement: (String, String) -> String) -> String {
        return TurnSecretRedactor.redactText(value, patterns: TurnSecretRedactor.credentialPatterns, replacement: replacement)
    }

    package static func maskFaceText(_ text: String) -> String {
        let redacted = redactText(text)
        return containsAuditSecret(redacted) ? "[REDACTED]" : redacted
    }

    static func digestReplacement(_ kind: String, _ value: String) -> String {
        let digest = SHA256Hex.of(utf8: value).prefix(12)
        return "[REDACTED_\(kind):\(digest)]"
    }

    public enum NameUse { case scriptInput, audit, approval }
    private static let scriptInputSecretNames: Set<String> = [
        "api_key", "apikey", "token", "password", "secret", "private_key", "authorization", "cookie", "credential",
        "access_token", "refresh_token", "passphrase", "client_secret", "credentials", "bearer"
    ]
    private static let auditSecretNames = [
        "api_key", "apikey", "token", "password", "secret", "private_key", "authorization", "cookie", "credential",
        "passphrase", "auth", "jwt", "bearer"
    ]
    private static let approvalSecretNames = [
        "api_key", "apikey", "token", "password", "secret", "private_key", "authorization", "cookie", "credential",
        "passwd", "auth"
    ]
    public static func isSecretName(_ name: String, use: NameUse) -> Bool {
        let key = name.lowercased()
        switch use {
        case .scriptInput: return scriptInputSecretNames.contains(key)
        case .audit: return auditSecretNames.contains { key.contains($0) }
        case .approval: return approvalSecretNames.contains { key.contains($0) }
        }
    }

    public static func secretPath(_ value: JSONValue, at path: String = "input") -> String? {
        switch value {
        case .string(let text): return containsAuditSecret(text) ? path : nil
        case .array(let list): return list.indices.lazy.compactMap { secretPath(list[$0], at: "\(path)[\($0)]") }.first
        case .object(let fields):
            return fields.keys.sorted().lazy.compactMap { key -> String? in
                if isSecretName(key, use: .scriptInput), fields[key] != .null { return "\(path).\(key)" }
                return secretPath(fields[key] ?? .null, at: "\(path).\(key)")
            }.first
        default: return nil
        }
    }

    private static let auditSecrets = TextMemo<Bool>(byteBound: 16 << 20) { _ in 1 }

    public static func containsAuditSecret(_ value: String) -> Bool {
        auditSecrets.value(for: value, compute: inspectsAsAuditSecret)
    }

    private static func inspectsAsAuditSecret(_ value: String) -> Bool {
        if TurnSecretRedactor.containsCredential(value) { return true }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("-----BEGIN") && trimmed.contains("PRIVATE KEY") { return true }
        let length = trimmed.utf8.allSatisfy { $0 < 128 } ? trimmed.utf8.count : trimmed.prefix(25).count
        if trimmed.prefix(7).lowercased() == "bearer " && length > 24 { return true }
        if trimmed.hasPrefix("sk-") && length > 20 { return true }
        if trimmed.hasPrefix("ghp_") && length > 20 { return true }
        if trimmed.hasPrefix("xoxb-") && length > 20 { return true }
        if auditTokens.matches(trimmed) { return true }
        return false
    }

    private static let auditTokens = SecretPatterns([
        .init("AUDIT_TOKEN", #"\b(?:sk-[A-Za-z0-9_\-]{10,}|ghp_[A-Za-z0-9_]{10,}|xoxb-[A-Za-z0-9_\-]{10,})"#, signs: [["sk-", "ghp_", "xoxb-"]], options: []),
        .init("JWT", #"(?<![A-Za-z0-9_-])e[wy][A-Za-z0-9_-]{6,}\.e[wy][A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{8,}(?![A-Za-z0-9_-])"#, signs: [[".ey", ".ew"]], options: []),
    ])

    public struct FaceInput: Sendable {
        public let value: JSONValue
        fileprivate init(_ value: JSONValue) { self.value = value }
    }

    public actor FaceInputs {
        private struct Entry {
            let raw: JSONValue
            let safe: FaceInput
            let bytes: Int
            var stamp: UInt64
        }
        private static let maximumBytes = 16 * 1024 * 1024
        private static let maximumEntryBytes = 4 * 1024 * 1024
        private static let maximumParts = 64
        private static let maximumSlotsPerPart = 4
        private var kept: [String: [Entry]] = [:]
        private var totalBytes = 0
        private var clock: UInt64 = 0
        public init() {}

        public func prepare(id: String, input: JSONValue) throws -> FaceInput {
            try Task.checkCancellation()
            if var list = kept[id], let hit = list.firstIndex(where: { $0.raw == input }) {
                clock &+= 1
                var entry = list.remove(at: hit)
                entry.stamp = clock
                list.append(entry)
                kept[id] = list
                return entry.safe
            }
            let previous = kept[id]?.last
            let safe = mask(input, previous: previous?.raw, safe: previous?.safe.value)
            guard case .object = safe else { throw PartFaceInputError() }
            let byteCount = try safe.serializedData(pretty: false).count
            guard byteCount <= Self.maximumEntryBytes else { throw PartFaceInputError() }
            try Task.checkCancellation()
            let result = FaceInput(safe)
            retain(id: id, raw: input, safe: result, bytes: byteCount)
            return result
        }

        private func retain(id: String, raw: JSONValue, safe: FaceInput, bytes: Int) {
            guard bytes <= Self.maximumBytes / 4 else { return }
            clock &+= 1
            if kept[id] == nil {
                while kept.count >= Self.maximumParts {
                    guard evictOldestPart() else { break }
                }
            }
            var list = kept[id] ?? []
            if list.count >= Self.maximumSlotsPerPart {
                let removed = list.removeFirst()
                totalBytes -= removed.bytes
            }
            if list.isEmpty { kept.removeValue(forKey: id) } else { kept[id] = list }
            while totalBytes + bytes > Self.maximumBytes {
                guard evictOldestEntry() else { break }
            }
            var updated = kept[id] ?? []
            updated.append(Entry(raw: raw, safe: safe, bytes: bytes, stamp: clock))
            kept[id] = updated
            totalBytes += bytes
        }

        private func evictOldestPart() -> Bool {
            guard let victim = kept.min(by: { ($0.value.last?.stamp ?? 0) < ($1.value.last?.stamp ?? 0) })?.key,
                  let removed = kept.removeValue(forKey: victim) else { return false }
            for entry in removed { totalBytes -= entry.bytes }
            return true
        }

        private func evictOldestEntry() -> Bool {
            var oldestKey: String?
            var oldestIndex = 0
            var oldestStamp = UInt64.max
            for (key, list) in kept {
                for (index, entry) in list.enumerated() where entry.stamp < oldestStamp {
                    oldestStamp = entry.stamp
                    oldestKey = key
                    oldestIndex = index
                }
            }
            guard let key = oldestKey, var list = kept[key] else { return false }
            let removed = list.remove(at: oldestIndex)
            totalBytes -= removed.bytes
            if list.isEmpty { kept.removeValue(forKey: key) } else { kept[key] = list }
            return true
        }

        private func mask(_ value: JSONValue, previous: JSONValue?, safe: JSONValue?) -> JSONValue {
            if previous == value, let safe { return safe }
            switch value {
            case .string(let text):
                return .string(NativeAgentSecretRedactor.maskFaceText(text))
            case .array(let list):
                let old = previous?.arrayValue, masked = safe?.arrayValue
                return .array(list.enumerated().map { index, item in
                    mask(item, previous: old.flatMap { index < $0.count ? $0[index] : nil },
                         safe: masked.flatMap { index < $0.count ? $0[index] : nil })
                })
            case .object(let fields):
                return .object(Dictionary(uniqueKeysWithValues: fields.map { key, field in
                    (key, NativeAgentSecretRedactor.isSecretName(key, use: .scriptInput) && field != .null ? JSONValue.string("[REDACTED]")
                        : mask(field, previous: previous?.objectValue?[key], safe: safe?.objectValue?[key]))
                }))
            default: return value
            }
        }
    }

    private struct PartFaceInputError: LocalizedError {
        var errorDescription: String? { "part.call input is a JSON object of at most 4 MiB." }
    }
}
