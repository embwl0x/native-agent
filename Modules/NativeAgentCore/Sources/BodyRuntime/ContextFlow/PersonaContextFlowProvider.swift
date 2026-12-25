import MindCore
import Foundation
import SenseCore
import NativeAgentCore
import DeskCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `PersonaContextFlowProvider.swift` | `PersonaContextFlowProvider`: persona mirrors built from mind, with provenance |

actor PersonaContextFlowProvider: ContextRequiredDocumentMirrorProviding {
    private static let owner = ContextPersonaSourceNaming.owner
    private static let surfaces: [ContextSurface] = [
        .chat, .telegram, .ios, .slack, .workshop, .bridge, .bot,
    ]

    private let persona: PersonaEngine
    private let compiler: PersonaCompiler

    nonisolated let invalidationNamespaces: Set<String> = ["persona"]

    init(
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) {
        let standardizedRoot = dataRoot.standardizedFileURL
        let persona = standardizedRoot
            == PersistenceCore.defaultDataRoot().standardizedFileURL
            ? PersonaEngine(dataRoot: standardizedRoot)
            : PersonaEngine.isolated(dataRoot: standardizedRoot)
        self.persona = persona
        self.compiler = PersonaCompiler(engine: persona)
    }

    func contextSources() async throws -> (mirrors: [RequiredDocumentMirror], sourceIDs: Set<ContextSourceID>) {
        let requestedOverride = PersonaSelection.current()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedOverride = requestedOverride?.isEmpty == false ? requestedOverride : nil
        let held = SelfInMind.texts(try await MemoryStore.selfStorage(dataRoot: await persona.dataRootURL).selfInMind())
        let snapshots = try await compiler.contextSourceSnapshots(
            surfaces: Self.surfaces.map(\.rawValue),
            personaOverrides: selectedOverride.map { ["chat": $0] } ?? [:],
            held: held
        )

        var locators = Set<String>()
        for snapshot in snapshots {
            for document in snapshot.documents {
                locators.insert(Self.locator(personaID: snapshot.packet.personaId, document: document))
            }
        }
        let grouped = Dictionary(grouping: snapshots, by: { $0.packet.personaId })
        let mirrors = try grouped.keys.sorted().map { personaID in
            try Self.makeMirror(
                personaID: personaID,
                snapshots: grouped[personaID] ?? [],
                requestedPersonaOverride: selectedOverride
            )
        }
        return (mirrors, Set(locators.map { ContextStableID.source(owner: Self.owner, locator: $0) }))
    }

    static func makeMirror(
        personaID: String,
        snapshots: [PersonaContextSourceSnapshot],
        requestedPersonaOverride: String? = nil
    ) throws -> RequiredDocumentMirror {
        guard let canonical = snapshots.first else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        guard !snapshots.contains(where: { snapshot in
            snapshot.documents.contains { ContextSecretContentPolicy.containsSecretLikeContent($0.content) }
                || snapshot.packet.activeDocs.values.contains {
                    ContextSecretContentPolicy.containsSecretLikeContent($0)
                }
        }) else {
            throw RequiredDocumentMirrorError.secretLikeContent
        }
        let canonicalDocuments = canonical.documents
            .filter { !$0.surfaceOverride }
            .sorted { $0.canonicalOrder < $1.canonicalOrder }
        let documents = try canonicalDocuments.map { source in
            let locator = Self.locator(personaID: personaID, document: source)
            return try RequiredDocument(
                id: RequiredDocumentID(rawValue: "\(source.id).md"),
                canonicalOrder: source.canonicalOrder,
                sourceHash: ContextStableID.digest(parts: [source.content]),
                text: source.content,
                sourceID: ContextStableID.source(owner: Self.owner, locator: locator),
                permittedSurfaces: Set(Self.surfaces)
            )
        }
        let fingerprint = ContextStableID.digest(parts: documents.flatMap {
            [$0.id.rawValue, $0.sourceHash]
        })
        let contextPersonaID = ContextPersonaID(rawValue: personaID)
        let kernels = try snapshots.sorted { $0.packet.surface < $1.packet.surface }.map { snapshot in
            let activeKernelDocuments = snapshot.documents.filter {
                !$0.surfaceOverride && ($0.id == "SOUL" || $0.id == "VOICE")
            }.sorted { $0.canonicalOrder < $1.canonicalOrder }
            let includedIDs = activeKernelDocuments.map { RequiredDocumentID(rawValue: "\($0.id).md") }
            let key = try StablePromptKernelKey(
                personaID: contextPersonaID,
                surfaceVariant: ContextSurfaceVariant(rawValue: snapshot.packet.surface),
                sourceFingerprint: fingerprint
            )
            let surfaceID = "surface:\(snapshot.packet.surface)"
            guard !ContextSecretContentPolicy.containsSecretLikeContent(
                      PersonaCompiler.render(snapshot.packet.activeDocs, .init(documents: ["SOUL", "VOICE"]))),
                  !ContextSecretContentPolicy.containsSecretLikeContent(
                      PersonaCompiler.render(snapshot.packet.activeDocs, .init(documents: [surfaceID]))) else {
                throw RequiredDocumentMirrorError.secretLikeContent
            }
            return try StablePromptKernel(
                key: key,
                includedDocumentIDs: includedIDs,
                requestedPersonaOverride: snapshot.packet.surface == ContextSurface.chat.rawValue
                    ? requestedPersonaOverride : nil,
                surfaceGuidance: snapshot.packet.activeDocs[surfaceID]
            )
        }
        return try RequiredDocumentMirror(
            personaID: contextPersonaID,
            sourceFingerprint: fingerprint,
            documents: documents,
            kernels: kernels
        )
    }

    private static func locator(
        personaID: String,
        document: PersonaContextDocumentSource
    ) -> String {
        let component = document.surfaceOverride
            ? "surfaces/\(document.id.dropFirst("surface:".count)).md"
            : "\(document.id).md"
        return "persona/\(personaID)/\(component)"
    }
}
