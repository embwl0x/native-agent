import Foundation
import NativeAgentShared
// Blueprint: | `PlanUse+Words.swift` | One dated account reading in Providers, Diagnostics and the owner's turn, separating observed credit use from availability |

extension PlanUse {
    public var name: String { ProviderRouter.displayName(for: provider) }

    public var words: String { lines(compact: false).joined(separator: "\n") }

    public var balance: String? {
        let rows = lines(compact: false, privateOnly: true)
        return rows.isEmpty ? nil : rows.joined(separator: "\n")
    }

    package func accountWords(at now: Date) -> String {
        guard facts.values.contains(where: { $0.stands(at: now) }) else { return "I don’t have a current usage reading." }
        return (lines(compact: false, now: now) + lines(compact: false, privateOnly: true, now: now)).joined(separator: "\n")
    }

    func resets(_ credits: [Reset], count: Int?, now: Date) -> String {
        var rows: [String] = []
        let known = credits.filter { $0.status == "available" }
        if let count, count != known.count || count == 0 {
            let number = count == 1 ? "1 reset" : "\(count) resets"
            rows.append(number + " available at that reading" + (count > known.count ? ", some expiry details missing" : ""))
        }
        for credit in credits {
            let state: String
            if let expiry = credit.expiry {
                let date = expiry.formatted(date: .abbreviated, time: .shortened)
                if expiry > now { state = credit.status + ", expires " + date }
                else if credit.status == "redeemed" { state = "redeemed, expiry was " + date }
                else { state = "expired " + date }
            } else {
                state = credit.status + (credit.neverExpires ? ", no expiry" : ", expiry unknown")
            }
            rows.append(credit.title + " · " + state)
        }
        return rows.isEmpty ? "I can’t see any reset details" : rows.joined(separator: "\n")
    }

    private static func credits(_ value: String) -> String {
        let amount = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))?.formatted() ?? value
        return amount + " credits left"
    }

    private static let nearlyOut = 90.0

    public static func forTurn(at root: URL, thinkingOn current: String?) -> String? {
        let now = Date()
        func isLow(_ fact: Fact) -> Bool {
            if case let .window(_, _, used, _) = fact.value { return used >= nearlyOut && fact.stands(at: now) }
            return false
        }
        let plans = standing(at: root, providers: subscriptions).filter { $0.facts.values.contains(where: isLow) }
        var remaining = 88 + plans.flatMap { $0.facts.values }.filter(isLow).count * 40
        var lines: [String] = []
        for plan in plans.sorted(by: { $0.isCurrent(current) && !$1.isCurrent(current) }) {
            let words = plan.said(thinkingOn: current, space: remaining)
            guard let words else { continue }
            remaining -= words.count + 1
            lines.append(words)
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private func isCurrent(_ current: String?) -> Bool {
        current.map(ProviderInfo.accountRoute) == provider
    }

    private func said(thinkingOn current: String?, space: Int) -> String? {
        let heading = "find:\"\(name) usage\"" + (isCurrent(current) ? " (here)" : "")
        let parts = lines(compact: true, limit: space - heading.count)
        guard !parts.isEmpty else { return nil }
        return ([heading] + parts).joined(separator: ". ")
    }

    private func lines(compact: Bool, limit: Int = .max, privateOnly: Bool = false, now: Date = Date()) -> [String] {
        let clock = DateFormatter()
        clock.setLocalizedDateFormatFromTemplate("MMMdjm")
        func date(_ at: Date) -> String {
            compact ? clock.string(from: at) : at.formatted(date: .abbreviated, time: .shortened)
        }
        func newer(_ fact: Fact, than other: Fact?) -> Bool {
            guard let other else { return true }
            return fact.at > other.at && (fact.request == nil || fact.request != other.request)
        }
        let ordered = facts.filter { $0.value.stands(at: now) }.sorted { $0.key < $1.key }
        var entries: [(rank: Int, at: Date, text: String)] = []
        var full: Fact?
        var windows = 0
        for (key, fact) in ordered {
            let personal = key == "balance" || key == "resets" || key == "charge" || key.hasPrefix("private.")
            if !compact && personal != privateOnly { continue }
            let text: String
            let rank: Int
            switch fact.value {
            case let .window(family, minutes, used, reset):
                let span = minutes.map { minutes in
                    minutes == 10_080 ? "Week" : minutes.isMultiple(of: 60) ? "\(minutes / 60)h" : "\(minutes)m"
                }
                let label = [family, span].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                let left = 100 - min(100, max(0, used))
                let amount = left < 1 ? "<1%" : left.formatted(.number.precision(.fractionLength(0...2))) + "%"
                let state = left == 0 ? "used up" : amount + " left"
                let end = reset.map { (compact ? " until " : ", resets ") + date($0) } ?? ", reset time unknown"
                text = label + " " + state + end
                rank = left == 0 ? 0 : 3
                if left == 0, fact.at > (full?.at ?? .distantPast) { full = fact }
                windows += 1
            case .checked: continue
            case let .resets(count, credits):
                guard !compact else { continue }
                let earlier = key == "resets" && facts["private.resetCount"] != nil
                text = (earlier ? "Earlier reading · " : "") + resets(credits, count: count, now: now)
                rank = earlier ? 1 : 0
            case let .detail(words, until):
                guard !compact, !words.isEmpty else { continue }
                text = words + (until.map { " " + date($0) } ?? "")
                rank = key == "check" || key.hasSuffix(".check") ? -1 : 2
            case .plan(let plan):
                text = plan + " plan"
                rank = 4
            case .paying(let paid):
                text = paid ? "Credits used on that call" : "No credits used on that call"
                rank = 1
            case .balance(let value):
                text = Self.credits(value)
                rank = 2
            case .available(let has):
                text = has ? "Credits available" : "No credits available"
                rank = 6
            case .unlimited(let unlimited):
                text = unlimited ? "Unlimited credits" : "Limited credits"
                rank = unlimited ? 2 : 7
            }
            entries.append((rank, fact.at, text))
        }
        let failed = facts["check"].map { $0.value != .checked } ?? false
        if !compact, !privateOnly {
            var missing: [String] = []
            if windows == 0, Self.subscriptions.contains(provider), !failed { missing.append("the usage windows") }
            if facts["paying"] == nil || ordered.contains(where: { newer($0.value, than: facts["paying"]) }) {
                missing.append("whether I’m using credits now")
            }
            if !failed && facts["balance"] == nil && facts["private.credits"] == nil && facts["private.credits.check"] == nil
                && !(provider == "deepseek" && facts.keys.contains(where: { $0.hasPrefix("private.") })) {
                missing.append("the balance")
            }
            if !missing.isEmpty { entries.append((5, facts.values.map(\.at).max() ?? now, "I can’t see " + missing.formatted(.list(type: .and)))) }
        }
        if !compact, privateOnly, Self.subscriptions.contains(provider), let check = facts["check"], !failed {
            if facts["resets"] == nil && facts["private.resetCount"] == nil { entries.append((1, check.at, "I can’t see reset grants")) }
            if let balance = facts["balance"] { entries.append((3, balance.at, "I can’t see the credit source or expiry")) }
        }
        if compact, let full, newer(full, than: facts["paying"]) {
            entries.append((1, full.at, (full.answered ? "Answered then. " : "") + "Credit use unknown"))
        }
        entries.sort { ($0.rank, $0.text) < ($1.rank, $1.text) }
        var lines: [String] = []
        var space = min(limit, 67 + min(windows, 2) * 33)
        var previous: String?
        for entry in entries {
            let stamp = date(entry.at)
            let prefix = stamp == previous ? "" : (compact ? "Read " + stamp + " " : "Read " + stamp + " · ")
            let line = prefix + entry.text
            if compact, line.count + 2 > space { continue }
            space -= line.count + 2
            lines.append(line)
            previous = stamp
        }
        return lines
    }
}
