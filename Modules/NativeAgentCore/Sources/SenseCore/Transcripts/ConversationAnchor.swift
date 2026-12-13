import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared

// Blueprint: | `ConversationAnchor.swift` | `ConversationAnchor`, `mayAnchor`: Direct-user anchor; unknown protection holds retention |

public enum ConversationAnchor {
    public static func path(dataRoot: URL) -> URL {
        dataRoot
            .appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("anchor_pin.json")
    }

    public enum PublishRefusal: String, Sendable, Equatable {
        case emptySessionID
        case notADirectConversation
        case emptySource
        case supersededByNewerAnchor
        case alreadyAnchored
    }

    public enum PublishOutcome: Sendable, Equatable {
        case published(ConversationAnchorPin)
        case refused(PublishRefusal)
    }

    package struct ReadFailure: LocalizedError {
        let cause: any Error

        package var errorDescription: String? { cause.localizedDescription }
    }

    @discardableResult
    @concurrent public static func publish(
        sessionId: String,
        source: String,
        conversationKind: ChatThreadKind,
        dataRoot: URL = defaultDataRoot(),
        now: Date = Date(),
        onlyWhenNone: Bool = false
    ) async throws -> PublishOutcome {
        let cleanSession = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSession.isEmpty else { return .refused(.emptySessionID) }
        let cleanSource = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanSource.isEmpty else { return .refused(.emptySource) }
        guard conversationKind == .direct else { return .refused(.notADirectConversation) }

        let sessionsPath = dataRoot
            .appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("sessions.json")
        let anchorPath = path(dataRoot: dataRoot)

        return try await DurableFiles.withFileLock(sessionsPath) { () async throws -> PublishOutcome in
            let sessions = try SessionConversation(dataRoot: dataRoot)
            guard (sessions.kind(cleanSession) ?? conversationKind).isPersonConversation else { return .refused(.notADirectConversation) }
            let parent = anchorPath.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let existing = try Result { try readUnlocked(at: anchorPath) }.mapError(ReadFailure.init(cause:)).get()
            if onlyWhenNone, existing != nil { return .refused(.alreadyAnchored) }
            let committedStamp = NativeTimestampFormat.fractionalZulu(now)
            if let existing,
               let existingAt = existing.activityAt ?? NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(existing.pin.updatedAt),
               existingAt > now {
                return .refused(.supersededByNewerAnchor)
            }
            let pin = ConversationAnchorPin(
                sessionId: cleanSession,
                source: cleanSource,
                updatedAt: committedStamp
            )
            try await DurableFiles.writeJSON(
                .object([
                    "sessionId": .string(pin.sessionId),
                    "source": .string(pin.source),
                    "updatedAt": .string(pin.updatedAt),
                    "activityAt": .double(now.timeIntervalSince1970),
                ]),
                to: anchorPath
            )
            return .published(pin)
        }
    }

    public static func current(dataRoot: URL = defaultDataRoot()) -> ConversationAnchorPin? {
        do { return try readUnlocked(at: path(dataRoot: dataRoot))?.pin }
        catch {
            nativeLog("Conversation anchor unavailable: %@", error.localizedDescription)
            return nil
        }
    }

    public static func currentSessionId(dataRoot: URL = defaultDataRoot()) -> String? {
        current(dataRoot: dataRoot)?.sessionId
    }

    public static func checkedCurrent(dataRoot: URL = defaultDataRoot()) throws -> ConversationAnchorPin? {
        try readUnlocked(at: path(dataRoot: dataRoot))?.pin
    }

    public static func protectedSessionIds(dataRoot: URL = defaultDataRoot()) throws -> Set<String> {
        guard let pin = try readUnlocked(at: path(dataRoot: dataRoot))?.pin else { return [] }
        return [pin.sessionId]
    }

    public static func merged(
        into pinnedSessionIds: [String],
        anchorSessionId: String?
    ) -> [String] {
        guard let anchor = anchorSessionId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !anchor.isEmpty else { return pinnedSessionIds }
        return [anchor] + pinnedSessionIds.filter { $0 != anchor }
    }

    public static func mayAnchor(_ sessionId: String, dataRoot: URL = defaultDataRoot()) -> Bool {
        mayAnchor(sessionId, sessionsPath: path(dataRoot: dataRoot)
            .deletingLastPathComponent().appendingPathComponent("sessions.json"))
    }

    static func mayAnchor(_ sessionId: String, sessionsPath: URL) -> Bool {
        SessionConversation.kind(sessionId, dataRoot: sessionsPath.deletingLastPathComponent().deletingLastPathComponent())?.isPersonConversation == true
    }


    static func readUnlocked(at path: URL) throws -> (pin: ConversationAnchorPin, activityAt: Date?)? {
        let data: Data
        do { data = try Data(contentsOf: path) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { throw unavailable(path, error.localizedDescription) }
        let parsed: JSONValue
        do { parsed = try JSONValue.parse(data) }
        catch { throw unavailable(path, error.localizedDescription) }
        guard
              case .object(let object) = parsed,
              case .string(let sessionId)? = object["sessionId"] else {
            throw unavailable(path, "The saved anchor has no sessionId.")
        }
        let clean = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw unavailable(path, "The saved anchor has an empty sessionId.") }
        let root = path.deletingLastPathComponent().deletingLastPathComponent()
        let sessions = try SessionConversation(dataRoot: root)
        guard sessions.kind(clean)?.isPersonConversation == true else { return nil }
        let source: String = {
            if case .string(let value)? = object["source"] { return value }
            return ""
        }()
        let updatedAt: String = {
            if case .string(let value)? = object["updatedAt"] { return value }
            return ""
        }()
        let seconds: Double? = switch object["activityAt"] {
        case .double(let value)?: value
        case .int(let value)?: Double(value)
        default: nil
        }
        return (ConversationAnchorPin(sessionId: clean, source: source, updatedAt: updatedAt),
                seconds.flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0) : nil })
    }

    private static func unavailable(_ path: URL, _ reason: String) -> PersistenceCoreError {
        .ioFailure("""
            The conversation anchor at \(path.path) is unavailable: \(reason) Conversations have been left in place; repair or restore access to the saved \
            anchor, preserving its bytes.
            """)
    }
}
