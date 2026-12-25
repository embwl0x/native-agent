import BodyRuntime
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `BodyFaceTranscripts+Sittings.swift` | A shown conversation's sittings, each with a few of the pictures made in it, in one answer and without any of its rows |

extension BodyFaceTranscripts {
    func sittings(_ session: String) async throws -> [TalkSitting] {
        guard shows(session), Self.contact(session) == nil else {
            throw BodyFaceServices.failure("conversation_not_shown", "Open the conversation before looking at it from above.")
        }
        return try await Self.drawn(try await engine.transcripts.sittings(of: session))
    }

    @concurrent private static func drawn(_ sittings: [TranscriptSitting]) async throws -> [TalkSitting] {
        var drawn: [TalkSitting] = []
        for sitting in sittings {
            let pictures = sitting.pictured.isEmpty ? [] : await HeldRowMaker.pictures(in: sitting.pictured)
            drawn.append(.init(id: sitting.id, row: sitting.row, began: sitting.began, words: sitting.words, isUsers: sitting.isUsers,
                               pictures: Array(pictures.prefix(TalkSitting.pictureLimit)), morePictures: max(0, pictures.count - TalkSitting.pictureLimit)))
        }
        return drawn
    }
}
