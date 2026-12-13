import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `TrustCenter.swift` | `getTrust`, `applyPolicyPatchChecked`; Locked exact-generation writes preserve damaged authority. |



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
        _ patch: [String: JSONValue], preservingRemoteFromIOS: Bool,
        guardedByLockedPolicy: (@Sendable ([String: JSONValue]) throws -> Void)?
    ) async throws -> TrustPolicy {
        var patch = patch
        if preservingRemoteFromIOS, case .object(var macControl)? = patch["macControlPolicy"] {
            macControl.removeValue(forKey: "remote_from_ios_allowed")
            patch["macControlPolicy"] = .object(macControl)
        }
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
            let bootstrapWrite = current.isEmpty
            try guardedByLockedPolicy?(current)
            try Self.validateKnownAuthorityPolicyTypes(patch, against: defaults)
            var patch = patch
            if bootstrapWrite {
                for (k, v) in Self.freshInstallTrustPolicyAdditions where patch[k] == nil {
                    patch[k] = v
                }
            }
            let merged = Self.deepMerge(current, patch)
            try Self.validateKnownAuthorityPolicyTypes(merged, against: defaults)
            if merged == current { return current }
            try await DurableFiles.writeJSON(.object(merged), to: path)
            return merged
        }
        return normalizedTrustPolicy(saved: merged, defaults: defaults)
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
