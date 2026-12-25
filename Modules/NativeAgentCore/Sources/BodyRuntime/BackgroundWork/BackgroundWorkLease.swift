import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `BackgroundWorkLease.swift` | `BackgroundWorkLease` actor; persisted window claims and release of the holder’s newest unused claim |

public actor BackgroundWorkLease {
    private struct Unreadable: Error {}
    private let claims: Kept<[JSONValue]>

    public init(dataRoot: URL) {
        claims = .at(dataRoot.appendingPathComponent("background_lease.json"), empty: [], form: KeptForm(encode: {
            try JSONValue.object(["claims": .array($0)]).serializedData(pretty: true)
        }, decode: {
            guard case .array(let rows)? = try JSONValue.parse($0).objectValue?["claims"],
                  rows.allSatisfy({ Self.window($0)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }) else {
                throw Unreadable()
            }
            return rows
        }))
    }

    private static func window(_ claim: JSONValue) -> String? { claim.objectValue?["window"]?.stringValue }

    public func tryAcquire(holder: String, window: String) async -> Bool {
        let holder = holder.trimmingCharacters(in: .whitespacesAndNewlines)
        let window = window.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !holder.isEmpty, !window.isEmpty else { return false }
        return (try? claims.edit { claims -> Bool in
            guard !claims.contains(where: { Self.window($0) == window }) else { return false }
            claims.append(.object([
                "window": .string(window),
                "holder": .string(holder),
                "acquiredAt": .string(NativeTimestampFormat.plainZulu(Date())),
            ]))
            claims = Array(claims.suffix(32))
            return true
        }) ?? false
    }

    public func claim(window: String) async throws -> (holder: String, acquiredAt: String)? {
        guard let claim = try claims.read().last(where: { Self.window($0) == window })?.objectValue else { return nil }
        guard let holder = claim["holder"]?.stringValue, let acquiredAt = claim["acquiredAt"]?.stringValue else { throw Unreadable() }
        return (holder, acquiredAt)
    }

    public func releaseUnused(holder: String, window: String) async -> Bool {
        (try? claims.edit { claims -> Bool in
            guard let last = claims.last, Self.window(last) == window,
                  last.objectValue?["holder"]?.stringValue == holder else { return false }
            claims.removeLast()
            return true
        }) ?? false
    }
}
