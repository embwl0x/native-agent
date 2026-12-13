import Foundation
import PersistenceCore
// Blueprint: | `ChatSessionRetention+PinnedChats.swift` | Durable pins protect navigation and retention |

extension ChatSessionRetention {

    public enum CloseResult: Equatable, Sendable {
        case closed(encoded: String)
        case refusedInvalidSessionID
        case refusedAlreadyUnpinned
    }

    private struct PinState: Codable {
        var ids: [String]
        var publicationOwed: Bool

        private enum CodingKeys: String, CodingKey { case ids, publicationOwed }

        init(ids: [String], publicationOwed: Bool) {
            self.ids = ids
            self.publicationOwed = publicationOwed
        }

        init(from decoder: any Decoder) throws {
            if (try? decoder.unkeyedContainer()) != nil {
                self.init(ids: try decoder.singleValueContainer().decode([String].self), publicationOwed: false)
            } else {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                self.init(ids: try values.decode([String].self, forKey: .ids),
                          publicationOwed: try values.decode(Bool.self, forKey: .publicationOwed))
            }
        }
    }

    public nonisolated static func decode(_ raw: String) throws -> [String] {
        let cleanRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ids = try JSONDecoder().decode([String].self, from: Data(cleanRaw.utf8))
        return cleanedSessionIds(ids)
    }

    public static func load(dataRoot: URL = defaultDataRoot()) throws -> [String] {
        try loadPinState(dataRoot: dataRoot).ids
    }

    private static func loadPinState(dataRoot: URL) throws -> PinState {
        let bytes: Data
        do { bytes = try Data(contentsOf: macPinnedSessionIdsPath(dataRoot: dataRoot)) }
        catch CocoaError.fileReadNoSuchFile { return PinState(ids: [], publicationOwed: false) }
        var state = try JSONDecoder().decode(PinState.self, from: bytes)
        state.ids = cleanedSessionIds(state.ids)
        return state
    }

    @discardableResult
    public static func save(
        _ ids: [String],
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) throws -> String {
        let clean = cleanedSessionIds(ids)
        var state = try loadPinState(dataRoot: dataRoot)
        if state.ids != clean {
            state.ids = clean
            try writePinState(state, dataRoot: dataRoot)
        }
        return String(decoding: try JSONEncoder().encode(clean), as: UTF8.self)
    }

    package static func pin(_ id: String, dataRoot: URL) throws -> (changed: Bool, ids: [String], publicationOwed: Bool) {
        var state = try loadPinState(dataRoot: dataRoot)
        let ids = cleanedSessionIds(state.ids + [id])
        let changed = ids != state.ids
        if changed {
            state = PinState(ids: ids, publicationOwed: true)
            try writePinState(state, dataRoot: dataRoot)
        }
        return (changed, state.ids, state.publicationOwed)
    }

    package static func settlePinPublication(_ ids: [String], dataRoot: URL) throws -> Bool {
        let state = try loadPinState(dataRoot: dataRoot)
        guard state.ids == ids else { return false }
        if state.publicationOwed {
            try writePinState(PinState(ids: ids, publicationOwed: false), dataRoot: dataRoot)
        }
        return true
    }

    private static func writePinState(_ state: PinState, dataRoot: URL) throws {
        let encoder = JSONEncoder()
        let data = try state.publicationOwed ? encoder.encode(state) : encoder.encode(state.ids)
        try DurableFiles.writeDataAtomicDurable(data, to: macPinnedSessionIdsPath(dataRoot: dataRoot))
    }

    public static func closePinnedTab(
        sessionID: String,
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) throws -> CloseResult {
        let cleanSessionID = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSessionID.isEmpty else {
            return .refusedInvalidSessionID
        }

        let current = try load(dataRoot: dataRoot)
        guard current.contains(cleanSessionID) else {
            return .refusedAlreadyUnpinned
        }

        return .closed(encoded: try save(
            current.filter { $0 != cleanSessionID },
            dataRoot: dataRoot
        ))
    }

    @discardableResult
    public static func request(
        encodedPinnedIDs: String,
        dataRoot: URL = defaultDataRoot()
    ) throws -> Bool {
        try decode(encodedPinnedIDs) == load(dataRoot: dataRoot)
    }

    static func macPinnedChatSessionIds(dataRoot: URL) throws -> Set<String> {
        Set(try load(dataRoot: dataRoot))
    }

    public static func macPinnedSessionIdsPath(dataRoot: URL) -> URL {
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
