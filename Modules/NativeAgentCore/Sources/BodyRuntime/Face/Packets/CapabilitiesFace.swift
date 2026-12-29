import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `CapabilitiesFace.swift` | Capabilities answers what I can do and what I have learned to do: what I grew first (abilities by what they are for, helpers, senses), then what I was built with as one folded list; each part is read when its own owner changes, and an opened row's technical words are its document |

enum CapabilitiesFace {
    static let learned = "learned"
    static let builtIn = "built-in"
    static let builtInTitle = "What I was built with"

    @MainActor static func watch(_ engine: NativeAgentEngine) async {
        let pages = engine.pages, trust = engine.trust
        func changes(_ parts: String...) -> @MainActor @Sendable () async -> Void {
            { [weak pages] in for part in parts { await pages?.changed(page: "capabilities", part: part) } }
        }
        trust.capabilitiesDidChange = changes("features")
        engine.tools.capabilitiesDidChange = changes("features")
        engine.doctor.capabilitiesDidChange = changes("features")
        engine.connectors.capabilitiesDidChange = changes("features")
        let inputs = ["trust/policy.json", "security/mac_integration_permissions.json"].map { engine.dataRoot.appendingPathComponent($0) }
        let closed = PartCallError(code: "unavailable", message: "The Capabilities owner has closed.")
        func reads(_ read: @escaping @Sendable (NativeAgentEngine) async throws -> [PartFace.Section]) -> @Sendable () async throws -> [PartFace.Section] {
            { [weak engine] in
                guard let engine else { throw closed }
                return try await read(engine)
            }
        }
        await engine.watch(page: "capabilities", title: "Capabilities", parts: [
            .init("abilities", "My abilities", in: learned, "What I've learned to do", paths: inputs,
                  notifications: [AbilityStore.DidChange.name, AbilityStore.lastRunDidChange], read: reads { try await abilities($0.tools, dataRoot: $0.dataRoot) }),
            .init("helpers", "Helpers", in: learned, "What I've learned to do", notifications: [ContactThreadReadouts.HelpersDidChange.name],
                  renew: { [weak engine] in _ = await engine?.contactThreads.refreshHelpers() }, read: reads { try await helpers($0) }),
            .init("senses", "Senses", in: builtIn, builtInTitle, notifications: [SensesHub.DidBecomeReady.name, AbilityStore.lastRunDidChange],
                  read: reads { try await senses(dataRoot: $0.dataRoot) }),
            .init("features", "What I was built with", in: builtIn, builtInTitle, paths: TrustFacade.catalogFiles(engine.dataRoot), renew: { [weak engine] in
                guard let engine else { return }
                _ = try? await engine.connectors.refreshActions()
                _ = await engine.tools.refreshNativePower()
                _ = await engine.doctor.refreshHardening()
            }, read: reads { try await features($0) }),
        ])
        await pages.register(page: "capabilities", body: body(engine))
    }

    @concurrent nonisolated private static func helpers(_ engine: NativeAgentEngine) async throws -> [PartFace.Section] {
        let state = await MainActor.run {
            (records: engine.contactThreads.helpers, loaded: engine.contactThreads.helpersLoaded, failure: engine.contactThreads.helpersRefreshError)
        }
        if let failure = state.failure { throw PartCallError(code: "helpers_unavailable", message: failure) }
        guard state.loaded else { throw PartFaces.StillReading() }
        let rows = state.records.map { record in
            PartFace.Row(id: "helper." + record.definition.id.uuidString, title: record.definition.name,
                detail: TodayWords.firstSentence(record.definition.brief), value: record.definition.paused ? "Paused" : nil,
                tone: record.definition.paused ? .quiet : nil, open: "page:bots/" + record.id.uuidString)
        }
        guard !rows.isEmpty else { return [] }
        return [.init(id: learned, rows: [.init(id: "helpers", title: "Helpers that work for me", detail: names(rows), rows: rows)])]
    }

    nonisolated static func names(_ rows: [PartFace.Row]) -> String {
        func listed(_ rows: [PartFace.Row]) -> String {
            let named = rows.prefix(2).map(\.title), rest = rows.count - named.count
            return rest > 0 ? named.joined(separator: ", ") + " and \(rest) more" : named.joined(separator: " and ")
        }
        let asking = rows.filter(needsLook)
        return asking.isEmpty ? listed(rows) + "." : listed(asking) + (asking.count == 1 ? " needs you." : " need you.")
    }

    @MainActor private static func body(_ engine: NativeAgentEngine) -> PartFaces.Body {
        { [weak engine] item in
            guard let engine else { throw PartCallError(code: "unavailable", message: "The Capabilities owner has closed.") }
            if item.hasPrefix("ability."), let tool = engine.tools.authored.first(where: { abilityRowID($0) == item }) {
                return (try await abilityDocument(tool, dataRoot: engine.dataRoot), nil)
            }
            if item.hasPrefix("sense."), let record = try await SensesHub.shared.presentationRecords().0.first(where: { senseRowID($0) == item }) {
                return (await senseDocument(record, dataRoot: engine.dataRoot), nil)
            }
            if item.hasPrefix("capability."), let document = await featureDocument(String(item.dropFirst("capability.".count)), engine: engine) {
                return (document, nil)
            }
            throw PartCallError(code: "stale_row", message: "That row is no longer on Capabilities. Read Capabilities again.")
        }
    }
}
