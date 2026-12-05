import Synchronization
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `Keyring+Grants.swift` | Destination-bound secret grants, invalidation, renewal and revocation |

/// Serialize each secret's grant, removal and renewal on one queue so read/check/refresh/commit cannot spend a grant twice.
extension Keyring {
    /// Each grant or removal advances the name: an earlier sign-in cannot overwrite a grant that finished while it was under way.
    private static let generations = Mutex([String: Int]())

    public static func generation(_ name: String) -> Int { generations.withLock { $0[name, default: 0] } }

    static let signingIn = Mutex([String: String]())
    public static func signInNote(_ name: String) -> String? { signingIn.withLock { $0[name] } }

    /// Removal must follow operations already queued for that secret.
    public static func forget(_ name: String) async throws {
        try await OAuthTokenManager.queue(.secret(name)).run {
            generations.withLock { $0[name, default: 0] += 1 }
            try remove(name)
        }
    }

    /// Program grants bind to executable identity recorded at launch, not just a path.
    public enum Destination: Sendable, CustomStringConvertible {
        case host(String), program(path: String, identity: String)
        public var description: String {
            switch self { case .host(let host): "host \(host)"; case .program(let path, _): "program \(path)" }
        }
    }

    public struct Refusal: LocalizedError, Sendable {
        public let code: String
        public let message: String
        public var errorDescription: String? { message }
    }

    public static func granted(_ entry: Entry, hosts: [String], programs: [String]) throws -> Bool {
        guard Set(hosts).isSubset(of: entry.hosts) else { return false }
        for path in programs {
            guard let identity = AgentHostCommandLines.identity(ofExecutable: path) else {
                throw Refusal(code: "program_identity_unavailable", message: "The identity of program \(path) could not be read; its grant is unverified.")
            }
            guard entry.programs.contains(Program(path: path, identity: identity)) else { return false }
        }
        return true
    }

    /// Bind grants to the destinations shown on the card. Refuse stale generations and closed cards so an earlier sign-in cannot overwrite a newer
    /// decision.
    public static func grant(_ name: String, value: String, hosts: [String], programs: [String],
                             renewal: Renewal? = nil, account: String? = nil, generation: Int,
                             open: @escaping @Sendable () async -> Bool) async throws {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validName(name), !value.isEmpty else {
            throw Refusal(code: "bad_input", message: "A secret needs a name of lowercase letters, digits, . _ - and a value.")
        }
        try await OAuthTokenManager.queue(.secret(name)).run {
            guard Self.generation(name) == generation else {
                throw Refusal(code: "state_changed", message: "\(name) was changed while this was being granted, so nothing was kept.")
            }
            guard await open() else {
                throw Refusal(code: "declined", message: "The card was answered before this finished, so nothing was kept.")
            }
            try commitGrant(name, value: value, hosts: hosts, programs: programs, renewal: renewal, account: account)
            generations.withLock { $0[name, default: 0] += 1 }
        }
    }

    private static func commitGrant(_ name: String, value: String, hosts: [String], programs: [String], renewal: Renewal?, account: String?) throws {
        let bound = try programs.map { path in
            guard let identity = AgentHostCommandLines.identity(ofExecutable: path) else {
                throw Refusal(code: "not_found", message: "\(path) could not be read to bind the grant to it.")
            }
            return Program(path: path, identity: identity)
        }
        try save(name, Entry(value: value, hosts: Array(Set(hosts)).sorted(),
                             programs: bound.sorted { $0.path < $1.path }, renewal: renewal, at: Date(), account: account))
        for earned in try kept() where earned.entry.earnedBy?.contains(name) == true { try remove(earned.name) }
    }

    /// Read, destination check, renewal and commit share one queue per secret.
    public static func values(_ names: [String], to destination: Destination) async throws -> [String: String] {
        var values: [String: String] = [:]
        for name in names {
            guard validName(name) else {
                throw Refusal(code: "bad_input", message: "{{secret:\(name)}} is no secret name: names are lowercase letters, digits, . _ -.")
            }
            values[name] = try await current(name, to: destination)
        }
        return values
    }

    /// A credential a service handed back to a request carrying granted secrets: kept under exactly those secrets' destinations, never over a secret
    /// the user granted.
    public static func keepEarned(_ name: String, value: String, by parents: [String]) async throws {
        try await OAuthTokenManager.queue(.secret(name)).run {
            if let held = try entry(name), held.earnedBy == nil {
                throw Refusal(code: "bad_input", message: "\(name) is a secret the user granted; keep an earned credential under another name.")
            }
            let granted = try parents.compactMap { try entry($0) }
            try save(name, Entry(value: value, hosts: Array(Set(granted.flatMap(\.hosts))).sorted(),
                                 programs: Array(Set(granted.flatMap(\.programs))).sorted { $0.path < $1.path }, renewal: nil, at: Date(),
                                 earnedBy: Array(Set(zip(parents, try parents.map { try entry($0) }).flatMap { $1?.earnedBy ?? [$0] })).sorted()))
        }
    }

    /// After the service rejected `rejected`: each renewable secret still holding its rejected value is renewed; true when any value is new.
    public static func renewed(_ rejected: [String: String], to destination: Destination) async throws -> Bool {
        var changed = false
        for (name, sent) in rejected {
            let value = try await OAuthTokenManager.resolve(.secret(name), read: { try authorizedEntry(name, to: destination) },
                current: { entry in entry.renewal == nil || entry.value != sent ? entry.value : nil },
                renew: { entry in try await rotate(name, entry: entry) })
            changed = changed || value != sent
        }
        return changed
    }

    private static func current(_ name: String, to destination: Destination) async throws -> String {
        try await OAuthTokenManager.resolve(.secret(name), read: { try authorizedEntry(name, to: destination) }, current: { entry in
            if let renewal = entry.renewal,
               renewal.expires.map({ $0 <= Date().addingTimeInterval(OAuthGrantOperations.renewalMargin) }) == true {
                return nil
            }
            return entry.value
        }, renew: { entry in try await rotate(name, entry: entry) })
    }

    private static func authorizedEntry(_ name: String, to destination: Destination) throws -> Entry {
        guard let entry = try entry(name) else {
            throw Refusal(code: "no_secret", message: "No secret named \(name) is kept. Ask the user once: app card.request "
                + """
                    {kind:\"api_key\", target:\"secret:\(name)\", hosts:[…] and/or programs:[…], why}; the value goes from their card to the keyring, \
                    never through you.
                    """)
        }
        let allowed = switch destination {
        case .host(let host): Keyring.host(host).map(entry.hosts.contains) == true
        case .program(let path, _): entry.programs.contains { $0.path == path }
        }
        if case .program(let path, let identity) = destination, allowed, !entry.programs.contains(Program(path: path, identity: identity)) {
            throw Refusal(code: "program_changed", message: "\(path) changed since the user granted \(name) to it. "
                + "Ask again (card.request with replace:true and programs:[\"\(path)\"]) and they grant it as it is now.")
        }
        guard allowed else {
            let line = (entry.hosts.map { "host \($0)" } + entry.programs.map { "program \($0.path)" }).joined(separator: ", ")
            throw Refusal(code: "permission_denied", message: "Secret \(name) is granted for \(line.isEmpty ? "nowhere" : line), not \(destination). "
                + "Ask for it again naming \(destination); the card keeps where it already goes and adds this.")
        }
        return entry
    }

    private static func rotate(_ name: String, entry read: Entry) async throws -> String {
        var entry = read
        guard let renewal = entry.renewal else { throw Refusal(code: "not_connected", message: "Secret \(name) has no renewal grant.") }
        var answered: String?
        do {
            let answer = try await OAuthTokenManager.exchange(renewal)
            answered = account(answer.fields, hiding: [renewal.refreshToken, renewal.clientSecret])
            entry.value = answer.accessToken
            var updatedRenewal = renewal
            if let refresh = answer.refreshToken { updatedRenewal.refreshToken = refresh }
            updatedRenewal.expires = answer.expiresIn.map { Date().addingTimeInterval($0) }
            entry.renewal = updatedRenewal
        } catch let failure as ProviderFailure.Diagnostic {
            throw failure
        } catch {
            throw Refusal(code: "not_connected", message: "Secret \(name)'s sign-in could not be renewed (\(exchangeFailure(error))). "
                + "Ask for it again with replace:true, and the user signs in once more.")
        }
        if let account = entry.account, let answered, answered != account {
            throw Refusal(code: "not_connected", message: "Secret \(name)'s renewal answered for another account than \(account), the one the user granted; "
                + "nothing was kept or sent. Ask for it again with replace:true, and the user signs in once more.")
        }
        // A renewal commits only onto the entry it read; otherwise its result is dropped.
        guard try Self.entry(name) == read else {
            throw Refusal(code: "state_changed", message: "Secret \(name) changed while it was being renewed; nothing was sent. Call again.")
        }
        try save(name, entry)
        return entry.value
    }

    /// A failed exchange in fixed words: its HTTP status, never the service's text.
    static func exchangeFailure(_ error: Error) -> String {
        let error = error as NSError
        return error.domain == "NativeOAuthFlow" && error.code >= 300 ? "the token endpoint answered HTTP \(error.code)"
            : "the token endpoint gave no usable answer"
    }

    /// TLS token-endpoint identity may name the account, but strip every credential before exposing the subject.
    static func account(_ tokens: [String: Any], hiding credentials: [String?]) -> String? {
        guard let subject = (tokens["id_token"] as? String).flatMap({ jwtPayload($0)?["sub"] as? String }) else { return nil }
        return (credentials + [tokens["access_token"] as? String, tokens["refresh_token"] as? String]).compactMap { $0 }
            .filter { !$0.isEmpty }.reduce(subject) { $0.replacingOccurrences(of: $1, with: "[secret]") }
    }

    /// Only admitted provider evidence constructs renewal authority. A grant without a refresh token is nonrenewable. Refresh responses may keep the
    /// current renewal's refresh token by omitting a replacement (RFC 6749 §6).
    static func renewal(_ answer: OAuthGrantOperations.TokenResponse, token: String, clientID: String, clientSecret: String?,
                        clientAuth: String?, resource: String? = nil) -> Renewal? {
        guard let refresh = answer.refreshToken else { return nil }
        return Renewal(token: token, clientID: clientID, clientSecret: clientSecret, clientAuth: clientAuth, refreshToken: refresh,
                       expires: answer.expiresIn.map { Date().addingTimeInterval($0) }, resource: resource)
    }
}
