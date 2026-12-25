import CryptoKit
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `APNSSender.swift` | One APNs sender actor owns bounded transport, credential state, JWT reuse/expiry, rejection holds and signing |
public actor APNSSender {
    let deliverySession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }()

    static let providerTokenTTL: TimeInterval = 50 * 60

    private struct CachedProviderToken: Codable {
        let keyId: String
        let teamId: String
        let jwt: String
        let issuedAt: Date
        var holdUntil: Date?

        func save(to url: URL) throws {
            _ = try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(self), to: url, trackingRevision: false, privateFile: true)
        }
    }
    private var cachedProviderToken: CachedProviderToken?

    private var providerTokenRejected = false
    private var providerTokenStoreURL: URL?

    static let providerTokenUpdateBackoff: TimeInterval = 10 * 60

    static let providerTokenHardCap: TimeInterval = 58 * 60

    public init() {}

    func providerToken(_ config: APNSConfig) throws -> String {
        let current = Date()
        let storeURL = config.keyURL.deletingLastPathComponent().appendingPathComponent("apns_provider_token.json")
        if providerTokenStoreURL != storeURL {
            cachedProviderToken = nil
            providerTokenRejected = false
            providerTokenStoreURL = storeURL
        }
        if cachedProviderToken == nil, !providerTokenRejected {
            do {
                let data = try Data(contentsOf: storeURL)
                cachedProviderToken = try JSONDecoder().decode(CachedProviderToken.self, from: data)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            }
        }
        if let cached = cachedProviderToken,
           cached.keyId == config.keyId,
           cached.teamId == config.teamId,
           current >= cached.issuedAt {
            let age = current.timeIntervalSince(cached.issuedAt)
            if age < Self.providerTokenTTL {
                return cached.jwt
            }
            if let hold = cached.holdUntil, current < hold, age < Self.providerTokenHardCap {
                return cached.jwt
            }
        }
        let jwt = try Self.makeJWT(config, now: current)
        let token = CachedProviderToken(keyId: config.keyId, teamId: config.teamId, jwt: jwt, issuedAt: current)
        try CredentialFileLock.withLock(storeURL) {
            do { try token.save(to: storeURL) }
            catch { nativeLog("[APNS] could not persist provider token: %@", error.localizedDescription) }
        }
        cachedProviderToken = token
        providerTokenRejected = false
        return jwt
    }

    func noteRejection(reason: String?, jwt: String) throws {
        guard let reason, var token = cachedProviderToken, token.jwt == jwt, let url = providerTokenStoreURL else { return }
        switch reason {
        case "ExpiredProviderToken", "InvalidProviderToken":
            cachedProviderToken = nil
            providerTokenRejected = true
        case "TooManyProviderTokenUpdates":
            token.holdUntil = Date().addingTimeInterval(Self.providerTokenUpdateBackoff)
            cachedProviderToken = token
        default: return
        }
        try CredentialFileLock.withLock(url) {
            let data: Data
            do { data = try Data(contentsOf: url) }
            catch CocoaError.fileReadNoSuchFile { return }
            let saved = try JSONDecoder().decode(CachedProviderToken.self, from: data)
            guard saved.jwt == jwt else { return }
            if let cachedProviderToken {
                try cachedProviderToken.save(to: url)
            } else {
                try FileManager.default.removeItem(at: url)
                try DurableFiles.syncDirectory(url.deletingLastPathComponent())
            }
        }
    }
    static func rejectionReason(fromResponseBody data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reason = obj["reason"] as? String,
              !reason.isEmpty else { return nil }
        return reason
    }
    private static func makeJWT(_ config: APNSConfig, now: Date) throws -> String {
        let header = try base64URLJSON([
            "alg": "ES256",
            "kid": config.keyId,
        ])
        let claims = try base64URLJSON([
            "iss": config.teamId,
            "iat": Int(now.timeIntervalSince1970),
        ])
        let signingInput = "\(header).\(claims)"
        let signature = try config.key.signature(for: Data(signingInput.utf8)).rawRepresentation
        return "\(signingInput).\(signature.base64URLEncodedString())"
    }
    private static func base64URLJSON(_ obj: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        return data.base64URLEncodedString()
    }
}
