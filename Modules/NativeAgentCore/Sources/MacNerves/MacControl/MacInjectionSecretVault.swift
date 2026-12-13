import Foundation
// Blueprint: | `MacInjectionSecretVault.swift` | Short-lived secret storage for approved Mac operations |

public actor MacInjectionSecretVault {
    public static let shared = MacInjectionSecretVault()

    private struct Entry {
        let secrets: [String: String]
        let storedAt: Date
    }

    private var entries: [String: Entry] = [:]
    public static let ttlSeconds: Double = 3600

    public func store(approvalID: String, secrets: [String: String], now: Date = Date()) {
        prune(now: now)
        guard !secrets.isEmpty else { return }
        entries[approvalID] = Entry(secrets: secrets, storedAt: now)
    }

    public func take(approvalID: String, now: Date = Date()) -> [String: String]? {
        prune(now: now)
        guard let entry = entries.removeValue(forKey: approvalID) else { return nil }
        guard now.timeIntervalSince(entry.storedAt) <= Self.ttlSeconds else { return nil }
        return entry.secrets
    }

    private func prune(now: Date) {
        entries = entries.filter { now.timeIntervalSince($0.value.storedAt) <= Self.ttlSeconds }
    }
}
