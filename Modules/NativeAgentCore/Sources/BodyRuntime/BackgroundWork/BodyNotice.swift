import Foundation
import NativeAgentShared
import SenseCore
// Blueprint: | `BodyNotice.swift` | Publish and resolve one ordered body-notice episode |

enum BodyNotice {
    static func tell(key: String, from: String, finding: String, dataRoot: URL,
                     _ body: @escaping @Sendable (String) async throws -> Void) async throws {
        try await BodyNoticeWrites.shared.run(key: dataRoot.standardizedFileURL.path + "#" + key) {
            let id = try await episode(key: key, from: from, finding: finding, dataRoot: dataRoot)
            try await body(id)
        }
    }

    private static func episode(key: String, from: String, finding: String, dataRoot: URL) async throws -> String {
        let forPerson = ForPerson.at(dataRoot)
        let prefix = key + ":" + AttentionRouter.stableDigest(finding) + ":"
        let previous = try await forPerson.matters().first { $0.face?.from == from && $0.id.hasPrefix(key + ":") }
        if let previous, previous.progress != "resolved", previous.outcome?.domain != from, previous.id.hasPrefix(prefix) {
            return previous.id
        }
        if let previous { try await resolve(previous, dataRoot: dataRoot) }
        return prefix + UUID().uuidString.lowercased()
    }

    static func resolve(_ matter: Experience, dataRoot: URL) async throws {
        guard matter.progress != "resolved", matter.outcome?.domain != matter.face?.from else { return }
        let forPerson = ForPerson.at(dataRoot)
        // The user's terminal outcome stays theirs; the owner's clear still ends the episode after the user put it away.
        if matter.outcome != nil {
            try await ExperienceStore.at(dataRoot).append([.progress("resolved")], to: matter.id)
        }
        try await forPerson.answered(matter.id, evidence: nil, letGo: .cancelled)
        try await forPerson.putAway(matter.id, .resolved)
    }

    static func resolve(key: String, from: String, dataRoot: URL) async throws {
        try await BodyNoticeWrites.shared.run(key: dataRoot.standardizedFileURL.path + "#" + key) {
            for matter in try await ForPerson.at(dataRoot).matters()
                where matter.face?.from == from && matter.id.hasPrefix(key + ":") {
                try await resolve(matter, dataRoot: dataRoot)
            }
        }
    }
}

private actor BodyNoticeWrites {
    static let shared = BodyNoticeWrites()
    private var pending: [String: (token: UUID, work: Task<Result<Void, Error>, Never>)] = [:]

    func run(key: String, _ body: @escaping @Sendable () async throws -> Void) async throws {
        let previous = pending[key]?.work
        let token = UUID()
        let work = Task { () -> Result<Void, Error> in
            _ = await previous?.value
            do { try await body(); return .success(()) } catch { return .failure(error) }
        }
        pending[key] = (token, work)
        let result = await work.value
        if pending[key]?.token == token { pending[key] = nil }
        try result.get()
    }
}
