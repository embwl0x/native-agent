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
            try saved(at: anchorPath).edit {
                $0 = [
                    "sessionId": .string(pin.sessionId),
                    "source": .string(pin.source),
                    "updatedAt": .string(pin.updatedAt),
                    "activityAt": .double(now.timeIntervalSince1970),
                ]
            }
            NotificationCenter.default.post(ChatSessionIndexFile.DidChange())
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
        SessionConversation.kind(sessionId, dataRoot: dataRoot)?.isPersonConversation == true
    }

    private static func saved(at path: URL) -> Kept<[String: JSONValue]> {
        .at(path, empty: [:], form: .object(pretty: true) { object in
            guard let sessionId = object["sessionId"]?.stringValue else {
                throw PersistenceCoreError.ioFailure("The saved anchor has no sessionId.")
            }
            guard !sessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PersistenceCoreError.ioFailure("The saved anchor has an empty sessionId.")
            }
        })
    }

    static func readUnlocked(at path: URL) throws -> (pin: ConversationAnchorPin, activityAt: Date?)? {
        let object: [String: JSONValue]
        do { object = try saved(at: path).read() }
        catch { throw unavailable(path, error.localizedDescription) }
        guard let clean = object["sessionId"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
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
