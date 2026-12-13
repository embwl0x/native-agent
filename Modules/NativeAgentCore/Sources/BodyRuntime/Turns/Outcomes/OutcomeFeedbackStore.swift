import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `OutcomeFeedbackStore.swift` | `OutcomeFeedbackStore`, `recordConversationContinuation`, `reactionEvidenceKeys`. |

public enum OutcomeFeedbackError: Error, Sendable, Equatable {
    case invalidSessionID
    case invalidMessageID
    case transcriptMissing
    case transcriptCorrupt
    case feedbackStoreCorrupt
}

public struct OutcomeReactionEvidenceKey: Sendable, Hashable {
    public let sessionID: String
    public let messageID: String
    public let turnID: String

    public init(sessionID: String, messageID: String, turnID: String) {
        self.sessionID = sessionID
        self.messageID = messageID
        self.turnID = turnID
    }
}

public struct OutcomeFeedbackStore: Sendable {
    public static let schema = "response.feedback.v2"
    public static let continuationSchema = "response.reaction.v2"
    private static let detailKind = "feedback.reaction"

    private let dataRoot: URL
    private let clock: @Sendable () -> Date
    private let makeEventID: @Sendable () -> String
    private var store: ExperienceStore { ExperienceStore.at(dataRoot) }

    public init(
        dataRoot: URL,
        clock: @escaping @Sendable () -> Date = { Date() },
        makeEventID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.dataRoot = dataRoot
        self.clock = clock
        self.makeEventID = makeEventID
    }

    private static func feedbackRows(_ details: [ExperienceStore.Detail], subject: String) throws -> [[String: JSONValue]] {
        try details.filter { $0.kind == detailKind }.map { detail in
            guard case .object(let object)? = try? JSONValue.parse(detail.row), object["turnId"] == .string(subject) else {
                throw OutcomeFeedbackError.feedbackStoreCorrupt
            }
            return object
        }
    }

    @discardableResult
    public func recordConversationContinuation(
        sessionID rawSessionID: String,
        reactionMessageID rawReactionMessageID: String
    ) async throws -> JSONValue? {
        guard let sessionID = NativeAgentChatSessionID.normalizedPathComponent(rawSessionID) else {
            throw OutcomeFeedbackError.invalidSessionID
        }
        guard let reactionMessageID = OutcomeTraceIdentity.normalized(rawReactionMessageID) else {
            throw OutcomeFeedbackError.invalidMessageID
        }
        let history = SessionHistoryReader(dataRoot: dataRoot)
        let transcript = try history.transcriptPath(for: sessionID, transcriptURL: nil)
        let anchor: (messageID: String, turnID: String, surface: String)? = try await DurableFiles.withFileLock(transcript) {
            let messages: [HistoryChatMessage]
            do {
                messages = try await history.checkedSavedMessages(forSessionId: sessionID)
            } catch let error as CocoaError where error.isFileAbsent {
                throw OutcomeFeedbackError.transcriptMissing
            } catch {
                throw OutcomeFeedbackError.transcriptCorrupt
            }
            guard messages.count >= 3,
                  let reaction = messages.last?.extras, case .object(let reactionRow) = reaction,
                  reactionRow["id"] == .string(reactionMessageID),
                  case .object(let assistant)? = messages[messages.count - 2].extras,
                  Self.hasCanonicalContinuation(
                    assistant: assistant, reaction: reaction,
                    precedingRows: messages.dropLast(2).reversed().lazy.map { $0.extras ?? .null }, sessionID: sessionID),
                  let outcome = ResponseOutcomeObservationV2.read(from: assistant, sessionID: sessionID),
                  OutcomeTraceIdentity.normalized(outcome.messageID) != nil,
                  OutcomeTraceIdentity.normalized(outcome.turnID) != nil,
                  OutcomeTraceIdentity.normalized(outcome.surface) != nil else {
                return nil
            }
            return (outcome.messageID, outcome.turnID, outcome.surface)
        }
        guard let anchor else { return nil }

        let rawEventID = makeEventID()
        let eventID = OutcomeTraceIdentity.normalized(rawEventID)
            ?? CausalTransitionEvidence.opaqueIdentity(rawEventID)
        let at = clock()
        let record: JSONValue = .object([
            "schema": .string(Self.continuationSchema),
            "eventId": .string(eventID),
            "messageId": .string(anchor.messageID),
            "turnId": .string(anchor.turnID),
            "sessionId": .string(sessionID),
            "surface": .string(anchor.surface),
            "reaction": .string("conversation_continued"),
            "reactionMessageId": .string(reactionMessageID),
            "observedAt": .string(NativeTimestampFormat.fractionalZulu(at)),
            "observedBy": .string("canonical_transcript_adjacency"),
            "payloadFree": .bool(true),
            "controlAuthority": .bool(false),
        ])
        let subject = anchor.turnID
        func continues(_ row: [String: JSONValue]) -> Bool {
            row["schema"] == .string(Self.continuationSchema) && row["reactionMessageId"] == .string(reactionMessageID)
        }
        let detail = ExperienceStore.Detail(source: "feedback", at: at, subject: subject, kind: Self.detailKind,
                                                row: try record.serializedData(pretty: false))
        let wrote = try await store.note(detail) { details in
            try Self.feedbackRows(details, subject: subject).contains { row in
                row["schema"] == .string(Self.continuationSchema) && row["reactionMessageId"] == .string(reactionMessageID)
            }
        }
        if wrote { return record }
        return try await readExistingFeedback(subjects: [subject]).compactMap(\.objectValue).first(where: continues).map(JSONValue.object)
    }

    static func hasCanonicalContinuation(
        assistant: [String: JSONValue],
        reaction: JSONValue,
        precedingRows: some Sequence<JSONValue>,
        sessionID: String
    ) -> Bool {
        guard assistant["role"] == .string("assistant"),
              assistant["sessionId"] == .string(sessionID),
              case .string(let assistantRunID)? = assistant["runId"],
              case .object(let row) = reaction,
              row["role"] == .string("user"),
              row["sessionId"] == .string(sessionID),
              case .string(let reactionMessageID)? = row["id"],
              OutcomeTraceIdentity.normalized(reactionMessageID) != nil else { return false }
        return hasOriginatingRequest(in: precedingRows, sessionID: sessionID, runID: assistantRunID)
    }

    package static func hasOriginatingRequest(
        in precedingRows: some Sequence<JSONValue>,
        sessionID: String,
        runID: String
    ) -> Bool {
        guard OutcomeTraceIdentity.normalized(runID) != nil else { return false }
        for value in precedingRows {
            guard case .object(let row) = value,
                  row["sessionId"] == .string(sessionID),
                  row["runId"] == .string(runID) else { return false }
            if row["role"] == .string("user") { return true }
            guard row["role"] == .string("tool") else { return false }
        }
        return false
    }

    public func reactionEvidenceKeys() async throws -> Set<OutcomeReactionEvidenceKey> {
        let existing = try await readExistingFeedback()
        return Set(existing.compactMap { row in
            guard case .object(let object) = row,
                  object["schema"] == .string(Self.schema)
                    || object["schema"] == .string(Self.continuationSchema),
                  case .string(let sessionID)? = object["sessionId"],
                  case .string(let messageID)? = object["messageId"],
                  case .string(let turnID)? = object["turnId"] else { return nil }
            return OutcomeReactionEvidenceKey(
                sessionID: sessionID, messageID: messageID, turnID: turnID
            )
        })
    }

    private func readExistingFeedback(subjects: [String]? = nil) async throws -> [JSONValue] {
        let details = try await store.details(.init(subjects: subjects, kinds: [Self.detailKind]))
        return try details.map { detail in
            let value: JSONValue
            do { value = try JSONValue.parse(detail.row) }
            catch { throw OutcomeFeedbackError.feedbackStoreCorrupt }
            guard case .object(let object) = value, object["turnId"] == .string(detail.subject) else {
                throw OutcomeFeedbackError.feedbackStoreCorrupt
            }
            if object["schema"] == .string(Self.schema) {
                guard case .string(let eventID)? = object["eventId"],
                      case .string(let turnID)? = object["turnId"],
                      case .string(let messageID)? = object["messageId"],
                      case .string(let reaction)? = object["reaction"],
                      OutcomeTraceIdentity.normalized(eventID) != nil,
                      OutcomeTraceIdentity.normalized(turnID) != nil,
                      OutcomeTraceIdentity.normalized(messageID) != nil,
                      (object["contextSelectionReceiptId"] == nil || {
                          guard case .string(let receiptID)? = object["contextSelectionReceiptId"] else {
                              return false
                          }
                          return OutcomeTraceIdentity.normalized(receiptID) != nil
                      }()),
                      reaction == "thumbs_up" || reaction == "thumbs_down",
                      (object["supersedesEventId"] == nil || {
                          guard case .string(let prior)? = object["supersedesEventId"] else { return false }
                          return OutcomeTraceIdentity.normalized(prior) != nil
                      }()),
                      object["payloadFree"] == .bool(true),
                      object["controlAuthority"] == .bool(false) else {
                    throw OutcomeFeedbackError.feedbackStoreCorrupt
                }
            } else if object["schema"] == .string(Self.continuationSchema) {
                guard case .string(let eventID)? = object["eventId"],
                      case .string(let turnID)? = object["turnId"],
                      case .string(let messageID)? = object["messageId"],
                      case .string(let sessionID)? = object["sessionId"],
                      case .string(let surface)? = object["surface"],
                      case .string(let reactionMessageID)? = object["reactionMessageId"],
                      case .string(let observedAt)? = object["observedAt"],
                      OutcomeTraceIdentity.normalized(eventID) != nil,
                      OutcomeTraceIdentity.normalized(turnID) != nil,
                      OutcomeTraceIdentity.normalized(messageID) != nil,
                      NativeAgentChatSessionID.normalizedPathComponent(sessionID) == sessionID,
                      OutcomeTraceIdentity.normalized(surface) != nil,
                      OutcomeTraceIdentity.normalized(reactionMessageID) != nil,
                      NativeTimestampFormat.parseISO8601FractionalFirst(observedAt) != nil,
                      object["reaction"] == .string("conversation_continued"),
                      object["observedBy"] == .string("canonical_transcript_adjacency"),
                      object["payloadFree"] == .bool(true),
                      object["controlAuthority"] == .bool(false) else {
                    throw OutcomeFeedbackError.feedbackStoreCorrupt
                }
            } else {
                throw OutcomeFeedbackError.feedbackStoreCorrupt
            }
            return value
        }
    }
}
