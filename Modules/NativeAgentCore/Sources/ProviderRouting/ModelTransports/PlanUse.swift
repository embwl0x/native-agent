import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
import os
// Blueprint: | `PlanUse.swift` | Dated allowance evidence bound to the sending account, folded by field across direct reads and call receipts, visible only for the current sign-in |

public struct PlanUse: Codable, Sendable, Equatable {
    public struct DidChange: NotificationCenter.AsyncMessage {
        public typealias Subject = NSObject
    }

    struct Reset: Codable, Sendable, Equatable {
        let title: String
        let status: String
        let expiry: Date?
        let neverExpires: Bool
    }

    struct Fact: Codable, Sendable, Equatable {
        enum Value: Codable, Sendable, Equatable {
            case window(name: String, minutes: Int?, used: Double, reset: Date?)
            case resets(count: Int?, credits: [Reset])
            case detail(String, until: Date? = nil)
            case checked
            case plan(String)
            case balance(String)
            case available(Bool)
            case unlimited(Bool)
            case paying(Bool)
        }
        let value: Value
        let at: Date
        let request: String?
        var answered = false

        func over(_ last: Fact) -> Fact {
            guard case let .resets(count?, credits) = value, count > 0, credits.isEmpty,
                  case let .resets(_, known) = last.value else { return self }
            return Fact(value: .resets(count: count, credits: known), at: at, request: request, answered: answered)
        }

        func stands(at now: Date) -> Bool {
            switch value {
            case .window(_, _, _, let reset?), .detail(_, let reset?): return reset > now
            case .window(_, nil, 0, nil): return false
            default: break
            }
            return true
        }
    }

    public let provider: String
    let account: String
    var facts: [String: Fact] = [:]
    static let subscriptions = ["anthropic_oauth_direct", "openai_oauth_direct"]
    static let keys = ["anthropic", "openai", "openrouter", "deepseek"]
    static let newest = Mutex<[String: PlanUse]>([:])

    static func identity(_ provider: String, root: URL, request: URLRequest? = nil) -> String? {
        let token = request?.value(forHTTPHeaderField: "Authorization").flatMap {
            $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : nil
        }
        let sent = token ?? request?.value(forHTTPHeaderField: "x-api-key")
        if request != nil, sent == nil { return nil }
        let binding: String
        switch provider {
        case "openai_oauth_direct":
            let path = ChatGPTTransport.preferredAuthPath(dataRoot: root)
            guard let blob = try? ChatGPTTransport.loadAuthBlob(at: path),
                  let tokens = blob["tokens"] as? [String: Any],
                  let access = OAuthRefreshBinding.string(tokens["access_token"]), sent == nil || sent == access,
                  let id = ChatGPTTransport.accountID(in: tokens),
                  request == nil || request?.value(forHTTPHeaderField: "chatgpt-account-id") == id else { return nil }
            let claims = jwtPayload(access)
            let auth = claims?["https://api.openai.com/auth"] as? [String: Any]
            let user = OAuthRefreshBinding.string(auth?["chatgpt_user_id"]) ?? OAuthRefreshBinding.string(claims?["sub"])
                ?? OAuthRefreshBinding.string(tokens["oauth_account_identity"])
            binding = id + "\u{1F}" + (user ?? "token:" + access)
        case "anthropic_oauth_direct":
            let path = root.appendingPathComponent("providers/anthropic_oauth_direct.json")
            guard let tokens = try? ProviderStateValidation.credentialMetadata(at: path),
                  let access = OAuthRefreshBinding.string(tokens["access_token"]), sent == nil || sent == access else { return nil }
            let organization = tokens["organization"] as? [String: Any]
            let id = OAuthRefreshBinding.string(tokens["oauth_account_identity"])
            binding = (id ?? "token:" + access) + "\u{1F}" + (OAuthRefreshBinding.string(organization?["uuid"]) ?? "")
        default:
            guard keys.contains(provider),
                  let fields = try? ProviderStateValidation.credentialMetadata(at: root.appendingPathComponent("providers/\(provider).json")),
                  fields["api_key"] == nil, let reference = fields[ProviderAPIKeyStore.referenceField] as? String,
                  sent == nil || (try? ProviderAPIKeyStore.read(reference)) == sent else { return nil }
            binding = reference
        }
        return SHA256Hex.of(utf8: [root.standardizedFileURL.path, provider, binding].joined(separator: "\u{1F}"))
    }

    static func sending(_ request: URLRequest, provider: String, root: URL, call: LLMCall) {
        guard !call.preview, subscriptions.contains(provider) || ["openrouter", "anthropic", "openai"].contains(provider),
              let receipt = LLMCallTraceRecorder.requestRecorded else { return }
        let reading = identity(provider, root: root, request: request).map { Self(provider: provider, account: $0) }
        receipt.withLock { $0.plan = reading }
    }

    mutating func merge(_ other: Self) {
        facts.merge(other.facts) { $0.at > $1.at ? $0 : $1.over($0) }
        if let budgets = facts["budgets"] {
            facts = facts.filter { !$0.key.hasPrefix("private.budget.") || $0.value.at >= budgets.at }
        }
    }

    private var paying: Bool? {
        guard case .paying(let paid)? = facts["paying"]?.value else { return nil }
        return paid
    }

    static func keyLimits(_ reply: [String: JSONValue], request: URLRequest, root: URL, at: Date) {
        let provider = "openrouter"
        guard let account = identity(provider, root: root, request: request) else { return }
        var reading = Reading(at: at)
        reading.routerKey(reply)
        guard !reading.fields.isEmpty else { return }
        let plan = Self(provider: provider, account: account, facts: reading.fields)
        newest.withLock { $0[account, default: plan].merge(plan) }
        NotificationCenter.default.post(DidChange())
    }

    static func heard(_ facts: [String: Fact], root: URL) -> String? {
        guard !facts.isEmpty, let receipt = LLMCallTraceRecorder.requestRecorded else { return nil }
        let reading = receipt.withLock { value -> Self? in
            value.plan?.facts.merge(facts) { $1.over($0) }
            return value.plan
        }
        guard let reading, identity(reading.provider, root: root) == reading.account else { return nil }
        let changed = newest.withLock { saved in
            let old = saved[reading.account]
            var use = old ?? reading
            use.merge(reading)
            saved[reading.account] = use
            return old?.paying != true && use.paying == true
        }
        NotificationCenter.default.post(DidChange())
        return changed ? "I’m answering on credits with your \(reading.name)." : nil
    }

    func detail(answered: Bool) -> JSONValue? {
        guard !facts.isEmpty else { return nil }
        var settled = self
        if answered {
            for (key, fact) in facts {
                if case .window(_, _, let used, _) = fact.value, used >= 100 { settled.facts[key]?.answered = true }
            }
            if settled != self {
                Self.newest.withLock { $0[account]?.merge(settled) }
                NotificationCenter.default.post(DidChange())
            }
        }
        return try? JSONValue.parse(JSONEncoder().encode(settled))
    }

    public static func restore(_ root: URL) async {
        do {
            let retained = try await ExperienceStore.at(root).planReadings(into: [String: Self]()) { readings, data in
                guard let reading = try? JSONDecoder().decode(Self.self, from: data) else { return }
                readings[reading.account, default: reading].merge(reading)
            }
            guard !retained.isEmpty else { return }
            newest.withLock { saved in
                for (key, reading) in retained { saved[key, default: reading].merge(reading) }
            }
            NotificationCenter.default.post(DidChange())
        } catch {
            ModuleLog(category: "PlanUse")("Could not read retained plan details: \(error.localizedDescription)", level: .error)
        }
    }

    public static func standing(at root: URL) -> [Self] {
        standing(at: root, providers: subscriptions + keys)
    }

    static func standing(at root: URL, providers: [String]) -> [Self] {
        let now = Date()
        return providers.compactMap { provider in
            guard let id = identity(provider, root: root), let reading = newest.withLock({ $0[id] }) else { return nil }
            return reading.facts.values.contains { $0.stands(at: now) } ? reading : nil
        }
    }
}
