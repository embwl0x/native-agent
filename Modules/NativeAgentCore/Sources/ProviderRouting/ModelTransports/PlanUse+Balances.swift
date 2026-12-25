import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PlanUse+Balances.swift` | Account balances, grants and per-key limits kept separate from the cost of a call |

extension PlanUse.Reading {
    func money(_ value: JSONValue?) -> String? {
        guard let value else { return nil }
        if let text = value.scalarText, text.hasPrefix("-"), let amount = PlanUse.amount(String(text.dropFirst())) {
            return "-" + amount
        }
        return PlanUse.amount(value.foundationObject)
    }

    func difference(_ total: String, _ spent: String) -> String {
        let locale = Locale(identifier: "en_US_POSIX")
        guard let total = Decimal(string: total, locale: locale), let spent = Decimal(string: spent, locale: locale),
              !(total - spent).isNaN else { return "unknown" }
        return NSDecimalNumber(decimal: total - spent).stringValue
    }

    mutating func deepSeek(_ reply: Fields) {
        if let ok = reply["is_available"]?.boolValue {
            put("funded", .detail(ok ? "Balance sufficient for API calls" : "Insufficient balance for API calls"))
        }
        for row in JSONValue.objectArray(reply["balance_infos"]) {
            guard let currency = PlanUse.label(row["currency"]?.stringValue) else { continue }
            var parts: [String] = []
            if let total = money(row["total_balance"]) { parts.append(total + " left") }
            if let paid = money(row["topped_up_balance"]) { parts.append(paid + " purchased") }
            if let grant = money(row["granted_balance"]) {
                parts.append(grant + " granted" + (grant == "0" ? "" : ", expiry unknown"))
            }
            if !parts.isEmpty { put("private." + currency, .detail(currency + " · " + parts.joined(separator: ", "))) }
        }
    }

    mutating func routerCredits(_ reply: Fields) {
        guard let data = reply["data"]?.objectValue, let total = money(data["total_credits"]), let spent = money(data["total_usage"]) else {
            put("private.credits.check", .detail("I couldn’t read the account balance"))
            return
        }
        let words = "\(difference(total, spent)) credits left · \(total) purchased, \(spent) spent, expiry unknown"
        put("private.credits.check", .checked)
        put("private.credits", .detail(words))
        if let grant = money(data["grant_credits"]), let used = money(data["grant_usage"]) {
            put("private.grants", .detail("Active grants · \(difference(grant, used)) of \(grant) credits left, expiry and restrictions unknown"))
        }
    }

    mutating func routerKey(_ reply: Fields) {
        guard let data = reply["data"]?.objectValue else {
            put("private.key.check", .detail("I couldn’t read this key’s limits"))
            return
        }
        put("private.key.check", .checked)
        let budgets = JSONValue.objectArray(data["budgets"])
        var complete = data["budgets"]?.arrayValue?.count == budgets.count
        var includesKey = false
        for (index, budget) in budgets.enumerated() {
            guard let scope = PlanUse.label(budget["scope"]?.stringValue), let left = money(budget["remaining_usd"]) else {
                complete = false
                continue
            }
            if scope == "key_limit" { includesKey = true }
            let date = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(budget["resets_at"]?.stringValue)
            let words = scope.replacingOccurrences(of: "_", with: " ") + " · USD \(left) left" + (date == nil ? ", reset unknown" : ", resets")
            put(scope == "key_limit" ? "private.key" : "private.budget.\(scope).\(index)", .detail(words, until: date))
        }
        if complete { put("budgets", .checked) }
        if !includesKey {
            if let left = money(data["limit_remaining"]) {
                let cadence = PlanUse.label(data["limit_reset"]?.stringValue)
                let reset = cadence.map { ", resets \($0), time unknown" } ?? (data["limit_reset"] == .null ? ", no reset" : ", reset unknown")
                put("private.key", .detail("Key limit · \(left) credits left" + reset))
            } else if data["limit"] == .null {
                put("private.key", .detail("No per-key spending limit"))
            }
        }
        if let expiry = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(data["expires_at"]?.stringValue) {
            put("key.expiry", .detail("Key expires", until: expiry))
        } else if data["expires_at"] == .null {
            put("key.expiry", .checked)
        }
    }
}
