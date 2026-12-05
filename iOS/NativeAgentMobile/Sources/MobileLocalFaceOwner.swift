import NativeAgentShared
// Blueprint: | `MobileLocalFaceOwner.swift` | Local phone page and document reading contract |

@MainActor protocol MobileLocalFaceOwner {
    var waitingOn: String { get }
    func readFace(_ request: FaceReadRequest) async throws -> PartFace
    func readText(_ request: FaceReadRequest) async throws -> String
}

extension MobileLocalFaceOwner {
    func readText(_ request: FaceReadRequest) async throws -> String {
        throw PartCallError(code: "local_document_missing", message: "This local page has no document named \(request.key).")
    }
}
