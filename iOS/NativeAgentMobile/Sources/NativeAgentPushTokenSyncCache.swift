import Foundation
import NativeAgentShared
// Blueprint: | `NativeAgentPushTokenSyncCache.swift` | Pairing-scoped push token registration receipt |

struct NativeAgentPushTokenSyncCache {
    struct PairingIdentity: Codable, Equatable, Sendable {
        var secretHash: String?
        var secretVersion: Int64
    }

    struct Fingerprint: Codable, Equatable, Sendable {
        var tokenHash: String
        var environment: String
        var bundleId: String
        var deviceId: String
        var pairing: PairingIdentity
    }

    struct Record: Codable, Equatable {
        var fingerprint: Fingerprint
        var registeredAt: Date
        var syncedAt: Date
    }

    static let defaultsKey = "NativeAgentMobile.lastSyncedAPNSToken"
    var defaults: UserDefaults = .standard

    func load() throws -> Record? {
        guard let stored = defaults.object(forKey: Self.defaultsKey) else { return nil }
        guard let data = stored as? Data else {
            throw SyncError.persistence(
                """
                    The saved APNS registration cache is not data. Repair NativeAgentMobile.lastSyncedAPNSToken in the phone's \
                    preferences; its value is retained.
                    """)
        }
        return try JSONDecoder().decode(Record.self, from: data)
    }

    func shouldSync(_ fingerprint: Fingerprint) throws -> Bool {
        guard let record = try load() else { return true }
        return record.fingerprint != fingerprint
    }

    func markSynced(_ fingerprint: Fingerprint, now: Date = Date()) throws {
        let record = Record(fingerprint: fingerprint, registeredAt: now, syncedAt: now)
        let data = try JSONEncoder().encode(record)
        defaults.set(data, forKey: Self.defaultsKey)
    }

    static func pairingIdentity(secret: Data?, secretVersion: Int64) -> PairingIdentity {
        PairingIdentity(
            secretHash: secret.map { SHA256Hex.of($0) },
            secretVersion: secretVersion
        )
    }

    static func fingerprint(
        token: String,
        environment: String,
        bundleId: String,
        deviceId: String,
        pairing: PairingIdentity
    ) -> Fingerprint {
        Fingerprint(
            tokenHash: SHA256Hex.of(utf8: token),
            environment: environment,
            bundleId: bundleId,
            deviceId: deviceId,
            pairing: pairing
        )
    }
}
