import Foundation
// Blueprint: | `BrowserActiveRunRegistry.swift` | Token-fenced registration and cancellation of active browser runs |

@MainActor
public final class BrowserActiveRunRegistry {
    public static let shared = BrowserActiveRunRegistry()

    private struct Entry {
        var token: UUID
        var cancel: @MainActor () -> Void
    }

    private var entries: [String: Entry] = [:]

    @discardableResult
    public func register(runID: String, cancel: @escaping @MainActor () -> Void) -> UUID {
        let token = UUID()
        entries[runID] = Entry(token: token, cancel: cancel)
        return token
    }

    public func unregister(runID: String, token: UUID) {
        guard entries[runID]?.token == token else { return }
        entries.removeValue(forKey: runID)
    }

    @discardableResult
    public func cancel(runID: String?) -> Bool {
        let key: String?
        if let runID, !runID.isEmpty {
            key = entries[runID] == nil ? nil : runID
        } else {
            key = entries.keys.sorted().first
        }
        guard let key, let entry = entries[key] else { return false }
        entry.cancel()
        return true
    }

    public func contains(runID: String) -> Bool {
        entries[runID] != nil
    }
}
