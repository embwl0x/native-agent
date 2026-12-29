import Foundation
import Darwin
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ChatGPTTransport+CredentialStorage.swift` | ChatGPTTransport pinned auth source, sign-in consent, checked auth storage, child mirroring and account evidence |

extension ChatGPTTransport {
    public enum AuthPathSource {
        case runtime
        case sharedCLI
        case commandCLI
    }

    public static func preferredAuthPath(
        dataRoot: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        allowSharedFallbacks: Bool = true,
        authPathOverride: URL? = nil,
        source: AuthPathSource = .runtime
    ) -> URL {
        if let authPathOverride { return authPathOverride }
        let shared = defaultUserCodexHome().appendingPathComponent("auth.json")
        let commandCLI = environment["CODEX_HOME"].flatMap { home in
            home.isEmpty ? nil : URL(fileURLWithPath: (home as NSString).expandingTildeInPath).appendingPathComponent("auth.json")
        }
        switch source {
        case .sharedCLI: return shared
        case .commandCLI: return commandCLI ?? shared
        case .runtime: break
        }
        func ownedPath(_ root: URL) -> URL {
            root.standardizedFileURL
                .appendingPathComponent("codex_home", isDirectory: true)
                .appendingPathComponent("auth.json")
        }
        func boundRootPath(_ root: URL) -> URL {
            let owned = ownedPath(root)
            if !credentialFileExists(at: owned), cliAdoptionConsent(dataRoot: root) == .allowed,
               credentialFileExists(at: shared) { return shared }
            return owned
        }
        if !allowSharedFallbacks {
            return ownedPath(dataRoot ?? PersistenceCore.defaultDataRoot())
        }
        let root = dataRoot ?? (!(environment["NATIVE_AGENT_DATA_ROOT"] ?? "").isEmpty
            ? PersistenceCore.defaultDataRoot(environment: environment) : PersistenceCore.defaultDataRoot())
        return boundRootPath(root)
    }

    private static func credentialFileExists(at url: URL) -> Bool {
        var info = stat()
        if unsafe lstat(url.path, &info) == 0 { return true }
        return errno != ENOENT
    }

    public static func hasAccessToken(at url: URL) throws -> Bool {
        try storedAccessToken(at: url) != nil
    }

    public static func defaultUserCodexHome() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex", isDirectory: true)
    }

    static func isUserCodexPath(_ path: URL) -> Bool {
        let home = defaultUserCodexHome()
        return NativeAgentWorkspaceRoot.relativePath(path.standardizedFileURL.path, under: home.standardizedFileURL.path) != nil
            || NativeAgentWorkspaceRoot.relativePath(path.resolvingSymlinksInPath().standardizedFileURL.path,
                under: home.resolvingSymlinksInPath().standardizedFileURL.path) != nil
    }


    public enum CLISessionAdoptionConsent: String {
        case allowed
        case declined
    }

    public enum CLISessionAdoptionConsentState: Equatable, Sendable {
        case missing
        case allowed
        case declined
        case corrupt(reason: String)

        public var decision: CLISessionAdoptionConsent? {
            switch self {
            case .allowed: return .allowed
            case .declined: return .declined
            case .missing, .corrupt: return nil
            }
        }
    }

    public static func cliAdoptionConsentPath(dataRoot: URL? = nil) -> URL {
        (dataRoot ?? PersistenceCore.defaultDataRoot())
            .appendingPathComponent("providers", isDirectory: true)
            .appendingPathComponent("cli_session_adoption.json")
    }

    public static func cliAdoptionConsent(dataRoot: URL? = nil) -> CLISessionAdoptionConsent? {
        cliAdoptionConsentState(dataRoot: dataRoot).decision
    }

    public static func cliAdoptionConsentState(
        dataRoot: URL? = nil
    ) -> CLISessionAdoptionConsentState {
        let path = cliAdoptionConsentPath(dataRoot: dataRoot)
        guard FileManager.default.fileExists(atPath: path.path) else {
            return .missing
        }
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch {
            return .corrupt(reason: "The saved consent record cannot be read: \(error.localizedDescription)")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["decision"] as? String,
              let decision = CLISessionAdoptionConsent(rawValue: raw) else {
            return .corrupt(reason: "The saved consent record is malformed or contains an unknown decision.")
        }
        return decision == .allowed ? .allowed : .declined
    }

    public static func recordCLIAdoptionConsent(
        _ decision: CLISessionAdoptionConsent,
        source: String,
        dataRoot: URL? = nil
    ) throws {
        let path = cliAdoptionConsentPath(dataRoot: dataRoot)
        if case .corrupt = cliAdoptionConsentState(dataRoot: dataRoot) {
            throw NSError(
                domain: "ProviderRouting.CLISessionAdoptionConsent", code: 1,
                userInfo: [NSLocalizedDescriptionKey:
                    "existing consent record is unreadable; refusing to overwrite it"])
        }
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let payload: [String: Any] = [
            "decision": decision.rawValue,
            "decidedAt": NativeTimestampFormat.plainZulu(Date()),
            "source": source,
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        try data.write(to: path, options: [.atomic])
    }

    @discardableResult
    public static func backupAndResetCorruptCLIAdoptionConsent(
        dataRoot: URL? = nil
    ) throws -> URL {
        let path = cliAdoptionConsentPath(dataRoot: dataRoot)
        guard case .corrupt = cliAdoptionConsentState(dataRoot: dataRoot) else {
            throw NSError(
                domain: "ProviderRouting.CLISessionAdoptionConsent", code: 2,
                userInfo: [NSLocalizedDescriptionKey:
                    "the consent record is not corrupt; no repair was performed"]
            )
        }
        let original = try Data(contentsOf: path)
        let backup = path.deletingLastPathComponent().appendingPathComponent(
            "cli_session_adoption.corrupt-\(UUID().uuidString.lowercased()).backup"
        )
        try original.write(to: backup, options: [.atomic])
        guard try Data(contentsOf: backup) == original else {
            throw NSError(
                domain: "ProviderRouting.CLISessionAdoptionConsent", code: 3,
                userInfo: [NSLocalizedDescriptionKey:
                    "the corrupt consent backup could not be verified"]
            )
        }
        try FileManager.default.removeItem(at: path)
        return backup
    }

    func loadAuthBlob() throws -> [String: Any]? {
        try Self.loadAuthBlob(at: resolveAuthPath())
    }

    static func loadAuthBlob(at path: URL) throws -> [String: Any]? {
        try checkedAuth(at: path)?.object
    }

    static func checkedAuth(at path: URL) throws -> (bytes: Data, object: [String: Any])? {
        do {
            guard let data = try ProviderStateValidation.dataIfPresent(at: path) else { return nil }
            let object = try ProviderStateValidation.credential(data: data)
            if let tokens = object["tokens"] as? [String: Any],
               let access = tokens["access_token"] as? String,
               access.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw CocoaError(.fileReadCorruptFile)
            }
            return (data, object)
        } catch {
            throw ProviderFailure.Diagnostic(cause: .routingUnavailable,
                detail: "ChatGPT credential \(path.path) could not be read: \(error.localizedDescription). Repair the saved credential before reconnecting.")
        }
    }

    static func storedAccessToken(at path: URL) throws -> String? {
        guard let blob = try loadAuthBlob(at: path),
              let tokens = blob["tokens"] as? [String: Any],
              let access = tokens["access_token"] as? String,
              !access.isEmpty else { return nil }
        return access
    }

    static func writeAuthBytesAtomically(_ data: Data, to path: URL) throws {
        guard !isUserCodexPath(path) else {
            throw LLMError.failure(.codexCLISessionExpired)
        }
        let parent = path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try DurableFiles.writeDataAtomicDurable(data, to: path.resolvingSymlinksInPath())
    }


    public static func codexChildHome(dataRoot: URL) -> URL {
        dataRoot.standardizedFileURL.appendingPathComponent("codex_child_home", isDirectory: true)
    }

    public static func codexHomeForChild(authPath: URL) -> URL {
        codexChildHome(mirroring: authPath) ?? authPath.deletingLastPathComponent()
    }

    public static func codexChildHome(mirroring authPath: URL) -> URL? {
        let home = authPath.standardizedFileURL.deletingLastPathComponent()
        guard authPath.lastPathComponent == "auth.json",
              home.lastPathComponent == "codex_home",
              !isUserCodexPath(authPath) else { return nil }
        return codexChildHome(dataRoot: home.deletingLastPathComponent())
    }

    private static func checkedCodexChildAuthPath(home: URL) throws -> URL {
        let root = home.standardizedFileURL.deletingLastPathComponent()
        let realRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let realHome = home.resolvingSymlinksInPath().standardizedFileURL
        let auth = home.appendingPathComponent("auth.json")
        let realAuth = auth.resolvingSymlinksInPath().standardizedFileURL
        let realAppHome = root.appendingPathComponent("codex_home", isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        guard realHome.path == realRoot.appendingPathComponent("codex_child_home").path,
              realAuth.path == realHome.appendingPathComponent("auth.json").path,
              realHome.path != realAppHome.path,
              !isUserCodexPath(realHome), !isUserCodexPath(realAuth) else {
            throw LLMError.underlying(message: "Codex child credential path leaves the data root; refusing to write it.")
        }
        return auth
    }

    @discardableResult
    static func writeCodexChildCopy(_ bytes: Data, of authPath: URL, sent: SentCredential? = nil) throws -> String? {
        guard let home = codexChildHome(mirroring: authPath) else { return nil }
        guard let blob = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let tokens = blob["tokens"] as? [String: Any] else {
            throw LLMError.notConfigured(provider: "openai_oauth_direct")
        }
        var childTokens: [String: Any] = ["refresh_token": ""]
        for key in ["id_token", "access_token", "account_id"] {
            if let value = tokens[key] { childTokens[key] = value }
        }
        let copy: [String: Any] = [
            "auth_mode": blob["auth_mode"] ?? "chatgpt",
            "OPENAI_API_KEY": NSNull(),
            "tokens": childTokens,
            "last_refresh": blob["last_refresh"] ?? NSNull(),
        ]
        try writeAuthBytesAtomically(
            JSONSerialization.data(withJSONObject: copy, options: [.prettyPrinted, .sortedKeys]),
            to: checkedCodexChildAuthPath(home: home)
        )
        return handedToken(tokens, sent: sent)
    }

    static func handedToken(_ tokens: [String: Any], sent: SentCredential?) -> String? {
        guard let token = tokens["access_token"] as? String, !token.isEmpty else { return nil }
        sent?.sending(token: token, owner: accountID(in: tokens))
        return token
    }

    @discardableResult
    static func syncCodexChildCopy(from authPath: URL, sent: SentCredential? = nil) throws -> String? {
        guard let home = codexChildHome(mirroring: authPath) else { return nil }
        return try CredentialFileLock.withLock(authPath) { () -> String? in
            if FileManager.default.fileExists(atPath: authPath.path) {
                return try writeCodexChildCopy(Data(contentsOf: authPath), of: authPath, sent: sent)
            }
            try removeCodexChildCopy(home: home)
            return nil
        }
    }

    static func removeAppCredentials(at authPath: URL) throws {
        guard !isUserCodexPath(authPath) else { return }
        try CredentialFileLock.withLock(authPath) {
            if let home = codexChildHome(mirroring: authPath) { try removeCodexChildCopy(home: home) }
            if FileManager.default.fileExists(atPath: authPath.path) { try FileManager.default.removeItem(at: authPath) }
        }
    }

    private static func removeCodexChildCopy(home: URL) throws {
        let copy = try checkedCodexChildAuthPath(home: home)
        if FileManager.default.fileExists(atPath: copy.path) { try FileManager.default.removeItem(at: copy) }
    }

    static func persistedExpiresAt(blob: [String: Any], tokens: [String: Any]) -> Int? {
        let raw: Any? = blob["expires_at"] ?? tokens["expires_at"]
        guard let raw = raw else { return nil }
        if let i = raw as? Int { return i }
        if let d = raw as? Double { return Int(exactly: d.rounded(.towardZero)) }
        if let s = raw as? String, let unix = TimeInterval(s) { return Int(exactly: unix.rounded(.towardZero)) }
        guard let expiry = parseExpiresAt(raw) else { return nil }
        return Int(exactly: expiry.timeIntervalSince1970.rounded(.towardZero))
    }

    static func tokenExpiresAt(_ token: String) -> Int? {
        guard let payload = jwtPayload(token, omittingEmptySubsequences: false) else { return nil }
        if let exp = payload["exp"] as? Int { return exp }
        if let exp = payload["exp"] as? Double { return Int(exactly: exp.rounded(.towardZero)) }
        return nil
    }

    static func extractAccountIDFromJWT(_ token: String) -> String? {
        guard let token = OAuthRefreshBinding.string(token),
              let payload = jwtPayload(token, omittingEmptySubsequences: false) else { return nil }
        guard let authClaim = payload["https://api.openai.com/auth"] as? [String: Any] else {
            return nil
        }
        return OAuthRefreshBinding.string(authClaim["chatgpt_account_id"])
    }

    static func accountID(in tokens: [String: Any]) -> String? {
        let claim = (tokens["access_token"] as? String).flatMap { extractAccountIDFromJWT($0) }
        return claim ?? OAuthRefreshBinding.string(tokens["account_id"])
    }

    func currentAccountID(accessToken: String) throws -> String? {
        if let account = Self.extractAccountIDFromJWT(accessToken) { return account }
        return try Self.storedAccountID(at: resolveAuthPath(), matchingAccessToken: accessToken)
    }

    static func storedAccountID(at path: URL, matchingAccessToken: String? = nil) throws -> String? {
        guard let blob = try loadAuthBlob(at: path) else { return nil }
        let tokens = (blob["tokens"] as? [String: Any]) ?? [:]
        let storedToken = tokens["access_token"] as? String
        if let matchingAccessToken, storedToken != matchingAccessToken {
            throw OAuthRequestAccount.changed("openai_oauth_direct")
        }
        guard storedToken != nil else { return nil }
        return accountID(in: tokens)
    }
}
