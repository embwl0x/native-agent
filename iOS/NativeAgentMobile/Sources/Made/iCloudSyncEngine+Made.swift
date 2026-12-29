import Foundation
import NativeAgentShared
// Blueprint: | `iCloudSyncEngine+Made.swift` | One part of a Make piece asked of the paired Mac by a signed action, refused in plain words when the Mac cannot send it |

extension iCloudSyncEngine {
    var pairingFingerprint: String? { AgentNameCache.fingerprint(pairingStore?.iCloudPairingSecret) }

    func checkMadePairing(_ pairing: String) throws {
        guard pairingFingerprint == pairing else {
            throw SyncError.persistence("This \(PhoneDevice.name) was paired again while this was coming over. Open it again.")
        }
    }

    func madeFilePart(_ request: MadeFileRequest, pairing: String) async throws -> (MadeFilePart, Data) {
        try Task.checkCancellation()
        try checkMadePairing(pairing)
        let lifecycle = lifecycleGeneration
        let asked = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        let response = try await sendActionAndWait(.make(action: MadeFileRequest.action, payload: ["request": asked]))
        guard lifecycle == lifecycleGeneration else { throw CancellationError() }
        if response["message"]?.hasPrefix("Unknown action") == true {
            throw SyncError.unsupported("The Mac needs its latest version of NativeAgent before I can bring this over.")
        }
        guard let file = try requireSuccessfulActionResponse(response)["file"] else {
            throw SyncError.persistence("The Mac answered without the file.")
        }
        return try await Self.decodePart(file, for: request)
    }

    @concurrent nonisolated private static func decodePart(_ file: String, for request: MadeFileRequest) async throws -> (MadeFilePart, Data) {
        let part = try JSONDecoder().decode(MadeFilePart.self, from: Data(file.utf8))
        let width = MadeFilePart.partBytes
        guard (0...MadeFilePart.sizeLimit).contains(part.size), part.parts == max(1, (part.size + width - 1) / width),
              part.part == request.part, (0..<part.parts).contains(part.part),
              request.version == nil || request.version == part.version, request.revision == nil || request.revision == part.revision,
              let data = part.data, data.count == min(width, part.size - part.part * width) else {
            throw SyncError.persistence("I couldn’t put this file together. Open it again.")
        }
        return (part, data)
    }
}
