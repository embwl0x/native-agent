import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import os
// Blueprint: | `AnthropicOAuthTransport.swift` | Anthropic CLI headers, marker streams and credential storage |

public final class AnthropicOAuthTransport: HTTPProviderProfile {
    public static let toolWire = ProviderToolWire.textMarkers
    public let providerId: String = "anthropic_oauth_direct"

    public static let productionSession: URLSession = ProviderHTTP.makeSession()

    let session = AnthropicOAuthTransport.productionSession
    private let endpoint = URL(string: "https://api.anthropic.com/v1/messages")
    private let refreshEndpoint = URL(string: ProviderOAuthConfig.anthropic.tokenEndpoint)
    private let authPathOverride: URL?
    public let telemetry: LLMCallTraceRecorder

    public init(
        authPathOverride: URL? = nil,
        telemetryDataRootOverride: URL? = nil
    ) {
        self.authPathOverride = authPathOverride
        self.telemetry = LLMCallTraceRecorder(dataRootOverride: telemetryDataRootOverride)
    }

    public func requestOutputTokens(model: String, call: LLMCall) throws -> Int {
        return try FirstPartyExecutionControls.anthropicMaxOutputTokens(
            model: model,
            requestedEffort: call.admission?.reasoningEffort,
            explicitOverride: nil, providerID: providerId, dataRoot: catalogRoot
        )
    }


    private static let anthropicVersion = "2023-06-01"
    private static let oauthBetaFeatures = [
        "claude-code-20250219",
        "oauth-2025-04-20",
        "fine-grained-tool-streaming-2025-05-14",
    ]
    private static let claudeCLIVersion = "2.1.353"

    static func apiHeaders(accessToken: String) -> [String: String] {
        return [
            "Authorization":      "Bearer \(accessToken)",
            "anthropic-version":  anthropicVersion,
            "anthropic-beta":     oauthBetaFeatures.joined(separator: ","),
            "x-app":              "cli",
            "user-agent":         "claude-cli/\(claudeCLIVersion)",
            "anthropic-dangerous-direct-browser-access": "true",
            "Accept":             "application/json",
            "Content-Type":       "application/json",
        ]
    }

    static func fireThinkingDeltaEvent(_ text: String, redacted: Bool, call: LLMCall) {
        guard call.inspectorThinkingSummarized else { return }
        guard call.turn != nil else { return }
        let safe = redacted ? text : TurnTraceRedactor.redactText(text)
        TurnTraceBus.fireFromContext(
            kind: "thinking.delta",
            payload: .object([
                "text": .string(safe),
                "redacted": .bool(redacted),
            ]), turn: call.turn
        )
    }


    static func coerceToClaudeModel(_ requested: String?) throws -> String {
        guard let r = requested?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty else {
            throw LLMError.modelUnavailable(provider: "anthropic_oauth_direct", model: "")
        }
        let lower = r.lowercased()
        if lower.hasPrefix("claude-") { return r }
        if lower.hasPrefix("anthropic/") {
            let suffix = String(r.dropFirst("anthropic/".count))
            if suffix.lowercased().hasPrefix("claude-") { return suffix }
        }
        throw LLMError.modelUnavailable(provider: "anthropic_oauth_direct", model: r)
    }

    private static func refuseNativeTools(_ tools: [LLMToolSchema]?) throws {
        guard let tools, !tools.isEmpty else { return }
        throw LLMError.providerError(message:
            "anthropic_oauth_direct never receives a native tools[] array (text tool lane only)")
    }

    var transport: any LLMTransport {
        HTTPStreamTransport(profile: self, prepare: prepare, diagnostic: { status, body, _ in
            let reason = ContextSecretContentPolicy.redactedFragment(String(decoding: body.prefix(600), as: UTF8.self))
            ModuleLog(subsystem: "NativeAgent", category: "Anthropic")("oauth HTTP \(status): \(reason)", level: .error)
        })
    }

    struct CallBlockEnd {
        private var text = ""
        private(set) var past: Int?
        var shouldCut: Bool { (past ?? 0) > 200 }

        mutating func yield(_ delta: String, to continuation: ReplyStream.Continuation, turn: Turn?) {
            if let past {
                self.past = past + delta.utf16.count
                return
            }
            text += delta
            guard let end = ToolCallParser.replyEnd(in: text, appended: delta.count) else {
                continuation.yield(.textDelta(delta))
                return
            }
            let over = max(0, text.utf16.count - end)
            let kept = delta.utf16.dropLast(over)
            if !kept.isEmpty { continuation.yield(.textDelta(String(decoding: kept, as: UTF16.self))) }
            TurnTraceBus.fireFromContext(kind: "provider.callBlockEnded", payload: .object(["units": .int(Int64(end))]), turn: turn)
            past = over
        }
    }

    package static func endingCallBlock(
        _ source: AsyncThrowingStream<LLMMessageStreamEvent, Error>, call: LLMCall
    ) -> AsyncThrowingStream<LLMMessageStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var end = CallBlockEnd()
                do {
                    for try await event in source {
                        guard case .textDelta(let delta) = event else { continuation.yield(event); continue }
                        end.yield(delta, to: continuation, turn: call.turn)
                        if end.shouldCut, call.preview || call.turn?.tokenBudget == nil { break }
                    }
                    continuation.finish()
                } catch {
                    if end.past == nil || Task.isCancelled || error is CancellationError { continuation.finish(throwing: error) }
                    else { continuation.finish() }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func prepare(_ input: ProviderStreamInput) async throws -> AnthropicMessagesWire {
        try Self.refuseNativeTools(input.tools)
        let model = try Self.coerceToClaudeModel(input.model)
        let substitutedFrom = substitutionTrace(requested: input.model, coerced: model)
        let messages = input.messages
        let system = input.system
        let call = input.call
        guard let endpoint else {
            throw LLMError.providerError(message: "Anthropic response endpoint is invalid; correct its provider configuration.")
        }
        let requestAccount = OAuthRequestAccount()
        try Task.checkCancellation()
        let accessToken = try await ensureFreshAccessToken(
            requestAccount: requestAccount)

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        for (k, v) in Self.apiHeaders(
            accessToken: accessToken
        ) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        var body = try Self.makeMessagesRequestBody(
            messages: messages,
            system: system,
            coercedModel: model,
            maxTokens: try requestOutputTokens(model: model, call: call),
            call: call, dataRoot: catalogRoot
        )
        Self.markStandingMemories(&body, call: call)
        req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        Self.dumpBodyIfEnabled(body, call: "streamMessages")

        return AnthropicMessagesWire(request: req, profile: self, model: model, call: call,
            payload: .markers(substitutedFrom: substitutedFrom, endsCalls: system?.contains(Self.textToolProtocolHeader) == true),
            cacheMarkers: Self.cacheMarkers(in: body))
    }


    var catalogRoot: URL {
        resolveAuthPath().deletingLastPathComponent().deletingLastPathComponent()
    }

    func resolveAuthPath() -> URL {
        if let override = authPathOverride { return override }
        return PersistenceCore.defaultDataRoot()
            .appendingPathComponent("providers", isDirectory: true)
            .appendingPathComponent("anthropic_oauth_direct.json")
    }

    func ensureFreshAccessToken(
        requestAccount: OAuthRequestAccount = OAuthRequestAccount()
    ) async throws -> String {
        let path = resolveAuthPath()
        return try await OAuthTokenManager.resolve(.file(path), read: { try Data(contentsOf: path) }, current: { [self] data in
            let object = try ProviderStateValidation.credential(data: data)
            try requestAccount.check(object, provider: providerId)
            guard let (token, expiry) = Self.accessTokenAndExpiry(in: object) else { return nil }
            return expiry.map { $0.timeIntervalSinceNow <= OAuthGrantOperations.renewalMargin } == true ? nil : token
        }, renew: { [self] data in
            try await refreshTokens(at: path, baseline: data, object: ProviderStateValidation.credential(data: data), requestAccount: requestAccount)
        })
    }

    private static func accessTokenAndExpiry(in obj: [String: Any]) -> (String, Date?)? {
        let tokens = OAuthRefreshBinding.tokenSet(obj, provider: "anthropic_oauth_direct")
        let access = tokens["access_token"] as? String
        guard let token = access, !token.isEmpty else { return nil }
        let expRaw: Any? = obj["expires_at"]
        let exp = expRaw.flatMap(parseExpiresAt)
        return (token, exp)
    }

    public static func credentialStatus(_ auth: [String: Any]?) -> (usable: Bool, detail: String, health: OAuthCredentialHealth) {
        let object = auth ?? [:]
        let tokens = OAuthRefreshBinding.tokenSet(object, provider: "anthropic_oauth_direct")
        if OAuthRefreshBinding.hasInvalidExpiry(object, provider: "anthropic_oauth_direct") {
            return (false, "Saved expires_at is invalid — repair the credential or sign in again",
                OAuthCredentialHealth(configured: false, expiresAt: nil, canRefresh: false))
        }
        let canRefresh = OAuthRefreshBinding.string(tokens["refresh_token"]) != nil
            && OAuthRefreshBinding.permitsRefresh(object, provider: "anthropic_oauth_direct")
        let token = accessTokenAndExpiry(in: object)
        let expiry = token?.1
        let fresh = token != nil && (expiry.map { $0.timeIntervalSinceNow > OAuthGrantOperations.renewalMargin } ?? true)
        let usable = fresh || canRefresh
        let detail = auth == nil ? "anthropic_oauth_direct.json missing or malformed"
            : token == nil ? (canRefresh ? "No access_token - refresh on next chat" : "no access_token - sign in required")
            : fresh ? (expiry == nil ? "Signed in" : "Signed in (valid)")
            : canRefresh ? "Access expired - refresh on next chat" : "Access expired and no refresh_token - re-auth required"
        return (usable, detail, OAuthCredentialHealth(configured: usable, expiresAt: expiry,
            canRefresh: canRefresh, requiresRefresh: !fresh))
    }


    @discardableResult
    private func refreshTokens(
        at path: URL, baseline: Data, object obj: [String: Any], requestAccount: OAuthRequestAccount
    ) async throws -> String {
        guard let refreshEndpoint else {
            throw LLMError.providerError(message: "Anthropic refresh endpoint is invalid; correct its provider configuration.")
        }
        try ProviderStateValidation.credential(obj)
        let tokenSet = OAuthRefreshBinding.tokenSet(obj, provider: "anthropic_oauth_direct")
        let refresh = tokenSet["refresh_token"] as? String
        guard let refreshToken = refresh, !refreshToken.isEmpty else {
            throw LLMError.notConfigured(provider: "anthropic_oauth_direct")
        }

        let answer = try await OAuthTokenManager.exchange(
            provider: providerId, endpoint: refreshEndpoint, client: ProviderOAuthConfig.anthropic.clientId,
            refresh: refreshToken, session: session, original: obj)
        let expiry = answer.expiresIn.map { NativeTimestampFormat.basicZulu(Date().addingTimeInterval($0)) }
        return try OAuthTokenManager.commit(path: path, baseline: baseline, provider: providerId,
            account: requestAccount, access: answer.accessToken, read: { try ProviderStateValidation.dataIfPresent(at: path) }) { current in
            var blob = try ProviderStateValidation.credential(data: current)
            blob["access_token"] = answer.accessToken
            if let refresh = answer.refreshToken { blob["refresh_token"] = refresh }
            blob.removeValue(forKey: "expires_in")
            blob["expires_at"] = expiry
            try saveAuthBlob(blob, to: path)
        }
    }

    private func saveAuthBlob(_ blob: [String: Any], to path: URL) throws {
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONSerialization.data(
            withJSONObject: blob,
            options: [.prettyPrinted, .sortedKeys]
        )
        try DurableFiles.writeDataAtomicDurable(data, to: path.resolvingSymlinksInPath())
    }
}
