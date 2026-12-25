import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `FaceActRouter+Capture.swift` | Finite native capture reads, the Make shelf read again for a piece about to open, and checked Diagnostics run presentations |

extension FaceActRouter {
    public func prepareWorkPaneCapture(_ pane: WorkPaneSnapshot) async throws {
        try await EngineFaceWorkProjection.prepareWorkPane(pane, engine: engine)
    }

    public func prepareMake() async throws { try await EngineFaceWorkProjection.prepareMake(engine: engine) }

    public func preparePageCapture(page: String, tab: String?, reader: UUID, renderer: UUID,
                                   pageFace: PartFaceSnapshot?) async throws -> InspectorFace? {
        _ = try await engine.layout.publish().get()
        if pageFace == nil { await engine.pages.observe(page: page, reader: reader, renderer: renderer) }
        var inspector: InspectorFace?
        switch (page, tab) {
        case ("memories", "knowledge"):
            _ = try await engine.trust.load()
            await engine.memory.loadGraph()
            try await EngineFaceProjection.prepareCapture(.knowledgeGraph, engine: engine)
            await engine.pages.refresh(page: "knowledge")
            await engine.pages.observe(page: "knowledge", reader: reader, renderer: renderer)
        case ("personality", "documents"):
            _ = try await engine.persona.loadProfile()
            _ = try await engine.persona.loadDocuments()
            try await readOnboardingFace()
        case ("personality", "dreams"):
            await engine.pages.refresh(page: "dreams")
            await engine.pages.observe(page: "dreams", reader: reader, renderer: renderer)
        case ("diagnostics", "Cognition"):
            await engine.pages.refresh(page: "cognition")
            await engine.pages.observe(page: "cognition", reader: reader, renderer: renderer)
            try await EngineFaceMindProjection.prepareCapture(.cognition, engine: engine)
            try await EngineFaceMindProjection.prepareCapture(.contextFlowHealth, engine: engine)
            await EngineFaceWorkProjection.prepareDiagnostics(engine: engine)
        case ("memories", "upkeep"):
            await engine.pages.refresh(page: "memory-upkeep")
            await engine.pages.observe(page: "memory-upkeep", reader: reader, renderer: renderer)
        case ("diagnostics", "Inspector"):
            inspector = try await engine.trace.readLive(after: nil)
        case ("simple", _):
            try await EngineFaceProjection.prepareCapture(.contacts, engine: engine)
            try await EngineFaceProjection.prepareCapture(.helpers, engine: engine)
        case ("simple_settings_menu", _):
            try await EngineFaceProjection.prepareCapture(.contacts, engine: engine)
            try await EngineFaceProjection.prepareCapture(.helpers, engine: engine)
            await engine.pages.refresh(page: "settings")
            await engine.pages.observe(page: "settings", reader: reader, renderer: renderer)
        default: break
        }
        await engine.pages.flush()
        return inspector
    }

    func readRun(_ id: String) async throws -> FaceActReply {
        let record = try await Self.readRunRecord(id, root: engine.dataRoot)
        await engine.face.post(RunFace(id: id, record: record, state: .ready), at: .run(id))
        return try Self.result(record)
    }

    @concurrent static func readRunRecord(_ id: String, root: URL) async throws -> RunRecord {
        guard let found = try await RuntimeReadouts.readRunLedger(dataRoot: root).first(where: { $0.id == id }) else {
            throw failure("run_not_found", "That run is absent from the checked ledger.")
        }
        return try NativeAppSecretRedactor.redactValue(JSONValue.fromEncodable(found)).decodedExactly(as: RunRecord.self)
    }
}
