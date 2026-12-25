import SenseCore
import CryptoKit
import PersistenceCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import MindCore
import MacNerves
// Blueprint: | `AppToolExecutor+HomeArrive.swift` | One world happening from the admitted caller |

extension AppToolExecutor {
    @MainActor
    func runHomeArrive(input: [String: JSONValue], turn: Turn) async -> JSONValue {
        let line = (input["line"]?.scalarText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let part = turn.partID else {
            return Self.doorRefusal("not_a_part", "home.arrive is a part's way to you; this call came from no part's run. Nothing was filed.",
                remedy: "none", "Say it in this turn instead.")
        }
        guard !line.isEmpty else {
            return Self.doorRefusal("invalid_args", "Pass line: what it should tell you. Nothing was filed.",
                remedy: "correct_arguments", "Call home.arrive with line.")
        }
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd"
        let day = format.string(from: Date())
        let eventKey = input["event_key"]?.scalarText
        if input["event_key"] != nil, eventKey?.isEmpty != false || (eventKey?.utf8.count ?? 0) > 1024 {
            return Self.failure("invalid_args", "event_key must be a nonempty string of at most 1024 bytes.")
        }
        let identity = Data((eventKey ?? line).utf8)
        let digest = SHA256Hex.encode(SHA256.hash(data: identity).prefix(8))
        let happening = Happening(.world, subject: "part:" + part, door: "part:" + part, words: part + ": " + line, content: line,
            once: "part:" + part + ":" + (eventKey == nil ? day : "event") + ":" + digest,
            peers: turn.peerSteering?.checkpointSources, elevated: turn.peerSteering?.elevatedSources, whose: turn.wordsRead?.before)
        do {
            guard try await ExperienceStore.at(root).experience(happening.id) == nil else {
                return .object(["status": .string("ok"), "effects": .string("none"), "detail": .string("This arrival is already known.")])
            }
        } catch {
            return Self.failure("record_unreadable", """
                The record could not say whether this arrival is already known (\(error.localizedDescription)), so nothing was filed. Call it again \
                once the record reads.
                """)
        }
        do {
            try await Attention.postChecked(happening, dataRoot: root)
        } catch {
            return ChatToolOutcome.failure(error: error, tool: "app", effects: .unknown)
        }
        return .object(["status": .string("ok"), "effects": .string("occurred"), "detail": .string("""
            In your mind: your weigh judges what it is worth, and worth that gathers on what it means opens a thought.
            """)])
    }
}
