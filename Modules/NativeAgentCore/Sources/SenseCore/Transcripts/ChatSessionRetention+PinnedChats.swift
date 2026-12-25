import Foundation
import PersistenceCore
// Blueprint: | `ChatSessionRetention+PinnedChats.swift` | The pinned conversations, one kept value, protect navigation and retention |

extension ChatSessionRetention {

    public enum CloseResult: Equatable, Sendable {
        case closed(pins: [String])
        case refusedInvalidSessionID
        case refusedAlreadyUnpinned
    }

    private struct PinState: Decodable {
        let ids: [String]

        private enum CodingKeys: String, CodingKey { case ids }

        init(from decoder: any Decoder) throws {
            if (try? decoder.unkeyedContainer()) != nil {
                ids = try decoder.singleValueContainer().decode([String].self)
            } else {
                ids = try decoder.container(keyedBy: CodingKeys.self).decode([String].self, forKey: .ids)
            }
        }
    }

    private static func pins(_ dataRoot: URL) -> Kept<[String]> {
        .at(macPinnedSessionIdsPath(dataRoot: dataRoot), empty: [], form: KeptForm(
            encode: { try JSONEncoder().encode($0) },
            decode: { cleanedSessionIds(try JSONDecoder().decode(PinState.self, from: $0).ids) }))
    }

    public static func load(dataRoot: URL = defaultDataRoot()) throws -> [String] { try pins(dataRoot).read() }

    package static func pin(_ id: String, dataRoot: URL) throws -> Bool {
        let changed = try pins(dataRoot).edit { ids in
            let next = cleanedSessionIds(ids + [id])
            defer { ids = next }
            return ids != next
        }
        if changed { NotificationCenter.default.post(ChatSessionIndexFile.DidChange()) }
        return changed
    }

    public static func closePinnedTab(
        sessionID: String,
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) throws -> CloseResult {
        let cleanSessionID = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSessionID.isEmpty else { return .refusedInvalidSessionID }
        let result = try pins(dataRoot).edit { ids -> CloseResult in
            guard ids.contains(cleanSessionID) else { return .refusedAlreadyUnpinned }
            ids.removeAll { $0 == cleanSessionID }
            return .closed(pins: ids)
        }
        if case .closed = result { NotificationCenter.default.post(ChatSessionIndexFile.DidChange()) }
        return result
    }

    static func macPinnedChatSessionIds(dataRoot: URL) throws -> Set<String> {
        Set(try load(dataRoot: dataRoot))
    }

    private static func macPinnedSessionIdsPath(dataRoot: URL) -> URL {
        dataRoot
            .appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("pinned_session_ids.json")
    }

    private static func cleanedSessionIds(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.compactMap { id -> String? in
            let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, seen.insert(clean).inserted else { return nil }
            return clean
        }
    }

}
