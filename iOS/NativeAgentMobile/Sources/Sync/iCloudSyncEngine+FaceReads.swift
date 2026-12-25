import Foundation
import NativeAgentShared
// Blueprint: | `iCloudSyncEngine+FaceReads.swift` | Signed document and structured page demands, revision-checked cursors and owner release |

extension iCloudSyncEngine {
    func releaseFaceRead(page: String, request: FaceReadRequest) async throws {
        let document = DocumentRequest(id: request.id, subject: .pageItem(page: page, item: request.key), pageRead: request, release: true)
        let rawRequest = String(decoding: try JSONEncoder().encode(document), as: UTF8.self)
        let result = try await faceReadResponse(["request": rawRequest, "cursor": "0"])
        guard let raw = result["page"] else { throw SyncError.persistence("The Mac did not acknowledge releasing this page demand.") }
        let response = try await Task.detached(priority: .userInitiated) {
            try JSONDecoder().decode(FaceReadPage.self, from: Data(raw.utf8))
        }.value
        guard response.id == request.id, response.revision == "released" else {
            throw SyncError.persistence("The Mac release reply does not name this page demand.")
        }
    }

    func faceReadFace(page: String, request: FaceReadRequest) async throws -> PartFace {
        let document = DocumentRequest(id: request.id, subject: .pageItem(page: page, item: request.key), pageRead: request)
        return try await readFacePages(document, structured: true).face
    }

    func faceRead(_ request: DocumentRequest) async throws -> String {
        try await faceReadPresentation(request).text
    }

    func faceReadPresentation(_ request: DocumentRequest) async throws -> FaceDocumentPresentation {
        try await readFacePages(request, structured: false)
    }

    private func faceReadResponse(_ payload: [String: String]) async throws -> [String: String] {
        let response = try await sendActionAndWait(.make(action: "faceRead", payload: payload))
        do { return try requireSuccessfulActionResponse(response) }
        catch SyncError.macRejected(let message) {
            guard let code = response["code"] else { throw SyncError.macRejected(message) }
            throw WireFailure(code: code, message: message, cause: nil, effects: .none)
        }
    }

    private func readFacePages(_ request: DocumentRequest, structured: Bool) async throws -> FaceDocumentPresentation {
        let lifecycle = lifecycleGeneration
        let rawRequest = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        var cursor = 0
        var revision: String?
        var chunks: [String] = []
        var face: PartFace?
        while true {
            try Task.checkCancellation()
            guard lifecycle == lifecycleGeneration else { throw CancellationError() }
            var payload = ["request": rawRequest, "cursor": String(cursor)]
            payload["revision"] = revision
            let result = try await faceReadResponse(payload)
            guard let raw = result["page"] else {
                throw SyncError.persistence(structured ? "The Mac did not return the requested page demand."
                    : "The Mac did not return the requested document page.")
            }
            let page = try await Task.detached(priority: .userInitiated) {
                try JSONDecoder().decode(FaceReadPage.self, from: Data(raw.utf8))
            }.value
            try Task.checkCancellation()
            guard lifecycle == lifecycleGeneration else { throw CancellationError() }
            guard page.id == request.id, page.cursor == cursor, revision == nil || revision == page.revision else {
                throw SyncError.persistence(structured ? "The Mac page reply does not match this demand's identity and revision."
                    : "The Mac document reply does not match this read and revision.")
            }
            chunks.append(page.text)
            if cursor == 0 && !structured {
                guard let projection = page.face else { throw SyncError.persistence("The Mac did not return this document's page.") }
                face = projection
            }
            if let next = page.next {
                guard next > cursor, !page.text.isEmpty else {
                    throw SyncError.persistence(structured ? "The Mac page cursor did not advance." : "The Mac document cursor did not advance.")
                }
                cursor = next
                revision = page.revision
                continue
            }
            if structured {
                let collected = chunks
                let decoded = await Task.detached(priority: .userInitiated) {
                    let text = collected.joined()
                    let face = try JSONDecoder().decode(PartFace.self, from: Data(text.utf8))
                    return FaceDocumentPresentation(text: text, face: face)
                }.result
                try Task.checkCancellation()
                guard lifecycle == lifecycleGeneration else { throw CancellationError() }
                return try decoded.get()
            }
            guard let face else { throw SyncError.persistence("The document has no page presentation.") }
            return FaceDocumentPresentation(text: chunks.joined(), face: face)
        }
    }
}
