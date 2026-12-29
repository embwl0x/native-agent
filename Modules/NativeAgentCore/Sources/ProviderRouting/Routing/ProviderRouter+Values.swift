import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import os
// Blueprint: | `ProviderRouter+Values.swift` | checked scalar vocabulary; no inferred controls |

extension ProviderRouter {
    nonisolated static func normalizeProviderId(_ raw: String) -> String {
        ProviderFamilyIdentity.normalize(raw)
    }
    nonisolated static func parseSurfacesFile(_ raw: JSONValue) -> (JSONValue, JSONValue, JSONValue) {
        guard case .object(let obj) = raw, !obj.isEmpty else {
            return (.object([:]), .object([:]), .object([:]))
        }
        var models: [String: JSONValue] = [:]
        var efforts: [String: JSONValue] = [:]
        var tiers: [String: JSONValue] = [:]
        for (surface, entry) in obj {
            switch entry {
            case .object(let inner):
                if let m = Self.stringFrom(.object(inner), key: "model") {
                    models[surface] = .string(m)
                }
                if case .string(let e)? = inner["reasoningEffort"], !e.isEmpty {
                    efforts[surface] = .string(e)
                }
                if case .string(let tier)? = inner["serviceTier"], !tier.isEmpty {
                    tiers[surface] = .string(tier)
                }
            default:
                continue
            }
        }
        return (.object(models), .object(efforts), .object(tiers))
    }
    nonisolated static func dropping(_ surfaces: Set<String>, from value: JSONValue) -> JSONValue {
        guard case .object(let obj) = value, !surfaces.isEmpty else { return value }
        return .object(obj.filter { !surfaces.contains($0.key) })
    }
    private nonisolated static let modelCharacters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:/+-")

    nonisolated static func normalizeModelIdStatic(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count <= 100 && trimmed.allSatisfy(modelCharacters.contains) ? trimmed : ""
    }
    nonisolated static func normalizeReasoningEffortStatic(
        _ raw: String,
        model: String?,
        providerID: String? = nil,
        supportedReasoningEfforts: [String]?
    ) throws -> String {
        let word = TextNormalization.trimmedLowercased(raw)
        let normalized = providerID == "deepseek" ? DeepSeekTransport.mappedEffort(word) : word
        guard let model, !model.isEmpty else { return normalized }
        guard let supported = supportedReasoningEfforts else {
            throw ProviderRoutingError.configurationFailed(
                "The Think controls for \(model) on \(providerID ?? "the selected account") are unknown. Refresh its catalog in Providers.")
        }
        if providerID == "openrouter", supported.isEmpty,
           normalized.isEmpty || normalized == "default" { return normalized }
        guard supported.contains(normalized) else {
            throw ProviderRoutingError.configurationFailed(
                "Think level '\(raw)' is unsupported for \(model). Choose one of \(supported.joined(separator: ", ")) in Providers.")
        }
        return normalized
    }
    nonisolated static func stringFrom(_ node: JSONValue, key: String) -> String? {
        node.objectValue?[key]?.nonemptyString
    }
}
