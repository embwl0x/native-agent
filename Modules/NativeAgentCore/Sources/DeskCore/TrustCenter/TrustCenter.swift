import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `TrustCenter.swift` | `getTrust`, `applyPolicyPatchChecked`, `policy(after:on:)` (the policy a patch would leave, by the same merge the write uses); Locked exact-generation writes preserve damaged authority. |



public actor TrustCenter {
    let dataRoot: URL
    let clock: @Sendable () -> Date

    public init(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.dataRoot = dataRoot
        self.clock = clock
    }

    public func getTrust() async throws -> TrustPolicy {
        try loadTypedPolicyChecked()
    }

    public func reauthorizeSafePolicy() async throws -> TrustPolicy {
        let path = Self.policyURL(dataRoot: dataRoot), defaults = defaultTrustPolicy()
        let saved = try await DurableFiles.withFileLock(path) {
            do {
                _ = try TrustPolicy(policyObject: try Self.loadRawPolicyChecked(at: path, defaults: defaults))
                throw TrustCenterError.invalidRequest
            } catch TrustCenterError.invalidRequest { throw TrustCenterError.invalidRequest }
            catch {
                guard let bytes = try Self.policyBytesChecked(at: path) else { throw TrustCenterError.invalidRequest }
                let backup = path.deletingLastPathComponent().appendingPathComponent("policy.unavailable-\(UUID().uuidString).json")
                try bytes.write(to: backup, options: .withoutOverwriting)
                var safe = defaults
                safe["permissionLevel"] = .string("strict")
                safe["enableAutonomy"] = .bool(false)
                safe["developerMode"] = .bool(false)
                try Self.validateKnownAuthorityPolicyTypes(safe, against: defaults)
                try await DurableFiles.writeJSON(.object(safe), to: path)
                return safe
            }
        }
        return try TrustPolicy(policyObject: saved)
    }

    package func applyPresetPatchChecked(
        _ patch: [String: JSONValue], guardedByLockedPolicy: (@Sendable ([String: JSONValue]) throws -> Void)?
    ) async throws -> TrustPolicy {
        let defaults = defaultTrustPolicy()
        let saved = try await applyPolicyPatchChecked(patch) { current in
            _ = try TrustPolicy(policyObject: self.normalizedTrustPolicy(saved: current, defaults: defaults, freshInstall: current.isEmpty))
            try guardedByLockedPolicy?(current)
        }
        return try TrustPolicy(policyObject: saved)
    }

    public func applyPolicyPatchChecked(
        _ patch: [String: JSONValue],
        guardedByLockedPolicy: (@Sendable ([String: JSONValue]) throws -> Void)? = nil
    ) async throws -> [String: JSONValue] {
        let path = Self.policyURL(dataRoot: dataRoot)
        let defaults = defaultTrustPolicy()
        let merged = try await DurableFiles.withFileLock(path) {
            let current = try Self.loadRawPolicyChecked(at: path, defaults: defaults)
            try guardedByLockedPolicy?(current)
            let merged = try Self.merging(patch, into: current, defaults: defaults)
            if merged == current { return current }
            try await DurableFiles.writeJSON(.object(merged), to: path)
            return merged
        }
        return normalizedTrustPolicy(saved: merged, defaults: defaults)
    }

    package nonisolated func policy(after patch: [String: JSONValue], on saved: [String: JSONValue]) throws -> TrustPolicy {
        let defaults = defaultTrustPolicy()
        return try TrustPolicy(policyObject: normalizedTrustPolicy(
            saved: Self.merging(patch, into: saved, defaults: defaults), defaults: defaults))
    }

    private nonisolated static func merging(
        _ patch: [String: JSONValue], into current: [String: JSONValue], defaults: [String: JSONValue]
    ) throws -> [String: JSONValue] {
        try validateKnownAuthorityPolicyTypes(patch, against: defaults)
        var patch = patch
        if current.isEmpty {
            for (k, v) in freshInstallTrustPolicyAdditions where patch[k] == nil { patch[k] = v }
        }
        let merged = deepMerge(current, patch)
        try validateKnownAuthorityPolicyTypes(merged, against: defaults)
        return merged
    }

    private nonisolated static func deepMerge(
        _ base: [String: JSONValue],
        _ patch: [String: JSONValue]
    ) -> [String: JSONValue] {
        var out = base
        for (key, value) in patch {
            if case .object(let patchObj) = value,
               case .object(let baseObj)? = out[key] {
                out[key] = .object(deepMerge(baseObj, patchObj))
            } else {
                out[key] = value
            }
        }
        return out
    }
}
