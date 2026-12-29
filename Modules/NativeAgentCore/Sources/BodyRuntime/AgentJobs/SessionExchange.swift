import Foundation
import PersistenceCore
// Blueprint: | `SessionExchange.swift` | One exchange as every read of another agent answers it, a contact's, a Codex thread's or a Claude session's: what was asked, what came of it and the evidence kept about it |

struct StoryPage: DoorAnswer {
    let exchanges: [SessionExchange]
    let clipped: Bool
    let nextCursor: String?
    var unplaced: Int? = nil
    var untrustedRemoteData: Bool? = nil
    var trusted: Bool? = nil

    var told: [String: JSONValue] {
        do { return try fields() }
        catch {
            return ["status": .string("unavailable"), "detail": .string("These exchanges could not be written out: " + error.localizedDescription),
                    "effects": .string("none"), "exchanges": .array([])]
        }
    }
}

struct SessionExchange: DoorAnswer {
    struct Also: Codable, Sendable {
        let text: String
        let at: String?
        let textClipped: Bool?
        let with: [String]?
        var saidNext: String? = nil
        var saidNextClipped: Bool? = nil
    }

    struct Changed: Codable, Sendable, Equatable {
        var files: [String]? = nil
        var filesMore: Int? = nil
        var commits: [String]? = nil
        var pushed: [String]? = nil
        var pushedMore: Int? = nil

        func including(_ previous: Self?) -> Self {
            guard let previous else { return self }
            func combined(_ a: [String]?, _ b: [String]?) -> [String]? {
                guard let a else { return b }
                let seen = Set(a)
                return a + (b ?? []).filter { !seen.contains($0) }
            }
            var result = self
            result.files = combined(previous.files, files)
            result.commits = combined(previous.commits, commits)
            result.pushed = combined(previous.pushed, pushed)
            return result
        }
    }

    struct Watch: Codable, Sendable {
        let job: String
        let state: String
        let clientID: String
        let readWith: ActionCall
        let stop: String?
    }

    var asked: String? = nil
    var askedBy: String? = nil
    var answer: String? = nil
    var lastSaid: String? = nil
    var during: [Also]? = nil
    var duringMore: Int? = nil
    var earlierCursor: String? = nil
    var endedAt: String? = nil
    var ended: String = ""
    var at: String? = nil
    var tookSeconds: Int? = nil
    var why: String? = nil
    var question: String? = nil
    var beganEarlier: Bool? = nil
    var alsoAsked: [Also]? = nil
    var alsoAskedMore: Int? = nil
    var alsoHeard: [String]? = nil
    var askedWith: [String]? = nil
    var changed: Changed? = nil
    var destination: Projects.Destination?

    mutating func trace(_ matches: [AgentJob]) {
        guard matches.count == 1, let job = matches.first else { return }
        destination = job.destination
        let read = job.readWith
        readWith = .object(["action": .string(read.action), "args": .object(read.args)])
    }

    var cursor: String? = nil
    var askedClipped: Bool? = nil
    var answerClipped: Bool? = nil
    var lastSaidClipped: Bool? = nil
    var whyClipped: Bool? = nil
    var questionClipped: Bool? = nil
    var turn: String? = nil
    var completion: String? = nil
    var savedStatus: String? = nil
    var nativeagentWatches: [Watch]? = nil
    var exchange: String? = nil
    var conversation: String? = nil
    var door: String? = nil
    var standing: String? = nil
    var agentID: String? = nil
    var steeredBy: [String]? = nil
    var untrustedRemoteData: Bool? = nil
    var trusted: Bool? = nil
    var answeredAt: String? = nil
    var deliveredAt: String? = nil
    var heldAnswer: String? = nil
    var heldAnswerDelivered: Bool? = nil
    var answerKeptShort: Bool? = nil
    var askedKeptShort: Bool? = nil
    var basedOn: JSONValue? = nil
    var releaseWith: JSONValue? = nil
    var readWith: JSONValue? = nil
    var replyWith: JSONValue? = nil
    var messageFacts: JSONValue? = nil
    var headline: String? = nil
    var state: String? = nil
    var detail: String? = nil
    var reason: String? = nil
    var delivery: String? = nil
    var error: JSONValue? = nil
    var executionError: String? = nil
    var readError: JSONValue? = nil
    var retentionError: JSONValue? = nil
    var remedy: JSONValue? = nil
    var repair: JSONValue? = nil
    var healed: JSONValue? = nil
    var needsInput: Bool? = nil
    var needsAuthentication: Bool? = nil
    var safeToResend: Bool? = nil
    var artifacts: JSONValue? = nil
    var parts: JSONValue? = nil
    var attribution: JSONValue? = nil
    var unverifiedReply: JSONValue? = nil
    var sourceAvailability: JSONValue? = nil
    var topicSlug: String? = nil
    var completedAt: String? = nil
    var deliveryOutcome: String? = nil
    var recoveryNote: String? = nil
    var replyState: String? = nil
    var originalOutcome: JSONValue? = nil
    var coverage: JSONValue? = nil
    var offset: Int? = nil
    var hasMore: Bool? = nil
    var nextOffset: Int? = nil
    var messageID: String? = nil
    var conversationID: String? = nil
    var taskID: String? = nil
    var continuation: String? = nil

    mutating func keep(_ facts: [String: JSONValue]) {
        func said(_ key: String) -> JSONValue? { facts[key].flatMap { $0 == .null ? nil : $0 } }
        detail = detail ?? said("detail")?.stringValue
        reason = said("reason")?.stringValue
        delivery = said("delivery")?.stringValue
        deliveredAt = deliveredAt ?? said("delivered_at")?.stringValue
        error = said("error")
        executionError = said("execution_error")?.stringValue
        readError = said("read_error")
        retentionError = said("retention_error")
        remedy = said("remedy")
        repair = said("repair")
        healed = said("healed")
        needsInput = said("needs_input")?.boolValue
        needsAuthentication = said("needs_authentication")?.boolValue
        safeToResend = said("safe_to_resend")?.boolValue
        artifacts = said("artifacts")
        parts = said("parts")
        attribution = said("attribution")
        unverifiedReply = said("unverified_reply")
        sourceAvailability = said("source_availability")
    }
}
