import CryptoKit
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `APNSSender+Readiness.swift` | Checked pairing, registration and optional APNs configuration. |
extension APNSSender {
    public func deliverableTargetCount(dataRoot: URL = PersistenceCore.defaultDataRoot()) async throws -> Int {
        let path = dataRoot.appendingPathComponent("paired_phones.json")
        do { return try PairedPhoneAuthority.pairedCountChecked(at: path) }
        catch { throw Self.notificationReadFailure(error, path: path) }
    }
    public func notificationReadiness(dataRoot: URL) async throws -> (supported: Bool, status: String, detail: String, paired: Int) {
        let paired = try await deliverableTargetCount(dataRoot: dataRoot)
        guard paired > 0 else { return (false, "not_paired", "No phone is paired.", paired) }
        return (
            true,
            "ready",
            """
                A phone is paired for notifications through iCloud. iPhone notification settings and Focus govern alerts; delivery and display are not yet \
                verified.
                """,
            paired)
    }
    private static func notificationReadFailure(_ error: Error, path: URL) -> NSError {
        NSError(domain: "NativeAgentAPNS", code: -5, userInfo: [
            NSFilePathErrorKey: path.path,
            NSLocalizedDescriptionKey: "Phone notification evidence could not be read from \(path.path)",
            NSUnderlyingErrorKey: error,
        ])
    }
    func loadTokens(dataRoot: URL, config: APNSConfig) throws -> (tokens: [APNSToken], errors: [String]) {
        let path = dataRoot.appendingPathComponent("notifications/push_tokens.json")
        let root: [String: JSONValue]
        do { root = try MacSyncMobileNotificationRelay.pushTokens(at: path).read() }
        catch { throw Self.notificationReadFailure(error, path: path) }
        var tokens: [String: APNSToken] = [:]
        var errors: [String] = []
        for (key, value) in root.sorted(by: { $0.key < $1.key }) {
            do {
                guard case .object(let obj) = value else { throw CocoaError(.propertyListReadCorrupt) }
                guard obj["token"] != nil else { continue }
                guard let token = obj["token"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !token.isEmpty, let deviceID = obj["deviceId"]?.stringValue, !deviceID.isEmpty,
                      deviceID == key, let environment = obj["environment"]?.stringValue,
                      let bundleID = obj["bundleId"]?.stringValue, !bundleID.isEmpty,
                      let lastSeen = obj["lastSeen"]?.stringValue else { throw CocoaError(.propertyListReadCorrupt) }
                let checked = try Environment.checked(environment)
                if let wanted = config.environment, checked != wanted { continue }
                if let topic = config.topic, bundleID != topic { continue }
                tokens[token] = APNSToken(
                    deviceId: deviceID, pairedDeviceID: obj["pairedDeviceID"]?.stringValue,
                    token: token, environment: checked, bundleId: bundleID,
                    updatedAt: lastSeen)
            } catch {
                errors.append("APNS registration \(key) in \(path.path) is unavailable: \(error.localizedDescription)")
            }
        }
        return (tokens.values.sorted { $0.deviceId < $1.deviceId }, errors)
    }
    enum Environment: String, Codable, Sendable {
        case production, development

        static func checked(_ value: String) throws -> Self {
            guard let environment = Self(rawValue: value) else {
                throw NSError(domain: "NativeAgentAPNS", code: -6, userInfo: [
                    NSLocalizedDescriptionKey: "Invalid APNS environment '\(value)'; expected production or development."
                ])
            }
            return environment
        }

        var host: String {
            switch self {
            case .production: "api.push.apple.com"
            case .development: "api.sandbox.push.apple.com"
            }
        }
    }
    struct APNSConfig: Sendable {
        let teamId: String
        let keyId: String
        let keyURL: URL
        let key: P256.Signing.PrivateKey
        let topic: String?
        let environment: Environment?

        static func loadIfPresent(from dataRoot: URL) throws -> APNSConfig? {
            let path = dataRoot
                .appendingPathComponent("config", isDirectory: true)
                .appendingPathComponent("apns.json")
            let data: Data
            do { data = try Data(contentsOf: path) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NSError(domain: "NativeAgentAPNS", code: -2, userInfo: [
                    NSLocalizedDescriptionKey: "The existing APNS configuration is not a JSON object."
                ])
            }
            let keyURL = URL(fileURLWithPath: try Self.requiredString(obj, "key_path"))
            return APNSConfig(
                teamId: try Self.requiredString(obj, "team_id"),
                keyId: try Self.requiredString(obj, "key_id"),
                keyURL: keyURL,
                key: try P256.Signing.PrivateKey(pemRepresentation: String(contentsOf: keyURL, encoding: .utf8)),
                topic: try Self.optionalConfigString(obj, "topic"),
                environment: try Self.optionalConfigString(obj, "environment").map(Environment.checked)
            )
        }
        private static func requiredString(_ obj: [String: Any], _ key: String) throws -> String {
            guard let value = obj[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NSError(domain: "NativeAgentAPNS", code: -4, userInfo: [
                    NSLocalizedDescriptionKey: "APNS config requires a nonempty string for \(key)."
                ])
            }
            return value
        }
        private static func optionalConfigString(_ obj: [String: Any], _ key: String) throws -> String? {
            guard let raw = obj[key] else { return nil }
            guard let value = raw as? String, !value.isEmpty else {
                throw NSError(domain: "NativeAgentAPNS", code: -4, userInfo: [
                    NSLocalizedDescriptionKey: "APNS config field \(key) must be a nonempty string when present."
                ])
            }
            return value
        }
    }
    internal struct APNSToken: Sendable {
        let deviceId: String
        let pairedDeviceID: String?
        let token: String
        let environment: Environment
        let bundleId: String
        let updatedAt: String
    }
}
