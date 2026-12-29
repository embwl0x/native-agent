import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ProviderHold.swift` | `ProviderHold`: the reason an account is waiting, which models it covers, when it is asked again and the one line said meanwhile; `Moved` when the choice changed while a turn waited |

public struct ProviderHold: Codable, Equatable, Sendable {
    struct Account: Codable, Equatable, Sendable {
        var credential = ""
        var owner: String?

        init(token: String? = nil, owner: String? = nil) {
            if let token, !token.isEmpty { credential = LLMProviderStatusFeed.fingerprint(token) }
            self.owner = owner.map(LLMProviderStatusFeed.fingerprint)
        }
    }

    private(set) var id: UUID
    public let provider: String
    var account: Account
    var models: [String]
    var wide: Bool
    var cause: ProviderFailure
    public let since: Date
    var until: Date?
    var next: Date?
    var asked = 1
    var listed: Bool

    init(provider: String, account: Account, model: String, cause: ProviderFailure, retryAfter: Int?, listed: Bool = true, at now: Date = Date()) {
        id = UUID()
        self.provider = provider
        self.account = account
        models = [model]
        wide = cause != .modelUnavailable
        self.cause = cause
        since = now
        self.listed = listed
        time(retryAfter, at: now)
    }

    var byScope: [Self] {
        guard cause == .modelUnavailable, models.count > 1 else { return [self] }
        return models.enumerated().map { index, model in
            var hold = self
            if index > 0 { hold.id = UUID() }
            hold.models = [model]
            return hold
        }
    }

    mutating func refused(_ model: String, account: Account, cause: ProviderFailure, retryAfter: Int?, at now: Date) {
        if !models.contains(model) { models.append(model) }
        self.account = account
        asked += 1
        if self.cause.reportedReason == .window, cause.reportedReason == .window,
           retryAfter == nil, let until, until > now { return pace(at: now) }
        self.cause = cause
        time(retryAfter, at: now)
    }

    var mayLiftEarly: Bool {
        switch reason {
        case .window, .balance, .keyLimit, .billing: true
        default: false
        }
    }

    private mutating func time(_ retryAfter: Int?, at now: Date) {
        until = retryAfter.map { now.addingTimeInterval(Double(max($0, 1))) }
        pace(at: now)
    }

    private mutating func pace(at now: Date) {
        switch cause {
        case .authExpired, .codexCLISessionExpired, .modelUnavailable, .noModel: next = until
        default:
            let time = until ?? now
            next = max(mayLiftEarly ? min(time, now.addingTimeInterval(3_600)) : time,
                       now.addingTimeInterval(Double(ProviderRecovery.spacing(asked - 1))))
        }
    }

    func stands(for now: Account) -> Bool {
        switch cause {
        case .authExpired, .codexCLISessionExpired: account.credential == now.credential
        default: account.credential == now.credential || (account.owner != nil && account.owner == now.owner)
        }
    }

    func sharesLimit(with route: String) -> Bool {
        provider == route || (cause.reportedReason == .window && ProviderInfo.accountRoute(provider) == ProviderInfo.accountRoute(route))
    }

    func covers(provider: String, account: Account, model: String) -> Bool {
        sharesLimit(with: provider) && stands(for: account) && (wide || models.contains(model))
    }

    static func cause(_ error: Error) -> ProviderFailure? {
        guard let cause = ProviderFailure.classify(error) else { return nil }
        switch cause {
        case .rateLimited, .quotaExceeded, .billingNotConfigured, .authExpired, .codexCLISessionExpired, .modelUnavailable, .noModel: return cause
        default: return nil
        }
    }

    package init?(admitting error: Error, provider: String, model: String) {
        guard let cause = Self.cause(error) else { return nil }
        self.init(provider: provider, account: Account(), model: model, cause: cause, retryAfter: nil)
    }

    var reason: ProviderFailure.Reason { cause.reason(for: provider) }

    package var waitsOnProvider: Bool {
        switch cause {
        case .rateLimited, .quotaExceeded: true
        default: false
        }
    }

    package func why(model: String) -> String {
        let name = Self.name(reason == .window ? ProviderInfo.accountRoute(provider) : provider)
        switch cause {
        case .noModel: return "I have nothing to think with yet. Sign in and choose a model in Providers on the Mac."
        case .modelUnavailable:
            return (model.isEmpty ? "The model I was set to is gone." : "\(name) no longer offers me \(model).") + " Choose another in Providers on the Mac."
        case .authExpired, .codexCLISessionExpired:
            return reason.line(name) + (reason == .key ? " Add one in Providers on the Mac." : " Reconnect in Providers on the Mac.")
        case .billingNotConfigured: return reason.line(name) + " Set it up there."
        default:
            let now = Date(), timing = cause.timing.flatMap { $0.date > now ? $0 : nil }
            let why = reason.line(name) + (timing.map { " " + $0.line } ?? "")
            guard let next, next > now else { return why }
            if let timing, abs(timing.date.timeIntervalSince(next)) < 2 { return why + " I'll try again then." }
            return why + " I'll try again at \(Self.clock(next))."
        }
    }

    static func name(_ provider: String) -> String {
        ProviderInfo.shownName(provider, runtime: ProviderRouter.displayName(for: provider)).replacingOccurrences(of: " subscription", with: "")
    }

    static func clock(_ date: Date, now: Date = Date()) -> String {
        let left = date.timeIntervalSince(now)
        let time = date.formatted(date: .omitted, time: abs(left) < 180 ? .standard : .shortened)
        if Calendar.current.isDate(date, inSameDayAs: now) { return time }
        return time + " on " + (left < 6 * 86_400 ? date.formatted(.dateTime.weekday(.wide)) : date.formatted(.dateTime.month(.wide).day()))
    }

    public struct Moved: Error, LocalizedError, Sendable {
        public let admission: ModelAdmission
        public var errorDescription: String? { "The account or model this was running on changed while it waited." }
    }
}
