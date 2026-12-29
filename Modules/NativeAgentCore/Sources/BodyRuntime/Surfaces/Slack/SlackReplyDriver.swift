import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
import os
// Blueprint: | `SlackReplyDriver.swift` | `SlackReplyDriver.deliver`: a reply's or a post's words and files go in the order the text has them, each once; each file keeps its own ending, one that was refused, changed or not confirmed is named and holds back nothing, and a live preview above a file that leads is taken down |

struct SlackReplyDriver: Sendable {
    enum Step: Sendable {
        case said
        case file(SlackPreparedReply, trouble: String?)
        case previewGone
    }

    enum Ending: Sendable {
        case delivered
        case fileUnconfirmed
        case held
        case rejected(String)
        case unknown(String)
        case truncated(String)
    }

    private enum Upload {
        case over(CarriedFile)
        case shut(String)
    }

    private static let shut: Set<String> = ["invalid_auth", "not_authed", "token_expired", "token_revoked",
        "account_inactive", "ratelimited", "rate_limited"]
    private static let passing: Set<String> = ["internal_error", "fatal_error", "service_unavailable", "request_timeout",
        "upload_allocation_incomplete", "unsafe_upload_url"]

    let reply: SlackPreparedReply
    let channel: String
    let threadTs: String?
    let dataRoot: URL
    var token: String? = nil
    var said = 0
    var previewTs: String? = nil
    var previewUnknown = false
    var messageID: String? = nil
    var stamp: (@Sendable (_ fingerprint: String) -> JSONValue)? = nil
    var permits: @Sendable () throws -> Bool = { true }
    var authorize: @Sendable () throws -> Void = { try Task.checkCancellation() }
    var beginDispatch: @Sendable () async throws -> Void = { try Task.checkCancellation() }
    let settled: @Sendable (Step) async throws -> Void

    func deliver() async throws -> Ending {
        var reply = reply, parts = reply.parts, preview = previewTs
        if let standing = preview, case .file? = parts.first {
            guard !Task.isCancelled, try permits() else { return .held }
            try authorize()
            let answer = try await SlackWebAPI.deleteMessage(standing, channel: channel, dataRoot: dataRoot, tokenOverride: token)
            let reason = Self.reason(answer)
            guard SlackSocketModeLoop.envelopeOK(answer)
                || Self.status(answer) == 0 && !Self.shut.contains(reason) && !Self.passing.contains(reason) else {
                throw SlackSocketModeError.api("Slack didn't take the live reply down: \(reason)")
            }
            try await settled(.previewGone)
            preview = nil
        }
        var text = parts.compactMap(\.text)
        var safe = TurnSecretRedactor.redactSlackTokens(in: text)
        var words = 0, index = 0
        while index < parts.count {
            let part = parts[index]
            index += 1
            switch part {
            case .words:
                words += 1
                guard words > said else { continue }
                guard !Task.isCancelled, try permits() else { return .held }
                if let ending = try await say(words - 1, in: safe, over: words == 1 ? preview : nil) { return ending }
                try await settled(.said)
            case .file(let file):
                guard reply.uploads[file].ending == nil else { continue }
                guard !Task.isCancelled, try permits() else { return .held }
                switch try await send(file, of: reply) {
                case .shut(let reason): return .rejected(reason)
                case .over(let ending):
                    let previous = reply.notices.count
                    reply = reply.ended(file, ending)
                    let notes = reply.notices
                    if notes.count > previous {
                        parts.append(.words(notes[previous]))
                        text.append(notes[previous])
                        safe = TurnSecretRedactor.redactSlackTokens(in: text)
                    }
                    try await settled(.file(reply, trouble: ending.trouble))
                }
            }
        }
        return reply.hasUnconfirmedFile ? .fileUnconfirmed : .delivered
    }

    private func say(_ index: Int, in safe: [String], over preview: String?) async throws -> Ending? {
        if previewUnknown { return .unknown("Live reply creation is unconfirmed; no second reply was posted") }
        var input: [String: JSONValue] = [
            "channel": .string(channel),
            "text": .string(safe[index]),
        ]
        if let stamp { input["metadata"] = stamp(reply.partFingerprint(index, count: safe.count)) }
        if index == 0, let messageID { input["client_msg_id"] = .string(messageID) }
        if let threadTs { input["thread_ts"] = .string(threadTs) }
        let begun = OSAllocatedUnfairLock(initialState: false)
        let posted: JSONValue
        do {
            posted = try await SlackWebAPI.postMessage(input: input, dataRoot: dataRoot, tokenOverride: token,
                updatingMessageTs: preview, beforeDispatch: beginning(begun))
        } catch {
            guard Self.mayHaveLanded(error, begun) else { throw error }
            return .unknown("Reply dispatch outcome is unknown: " + SlackSocketModeLoop.redact(String(describing: error)))
        }
        guard let refused = try? SlackWebAPI.isProvenMessageRejection(posted),
              let truncated = try? SlackWebAPI.hasTruncationWarning(posted) else {
            return .unknown("Slack's answer to the reply is unreadable")
        }
        guard SlackSocketModeLoop.envelopeOK(posted) else {
            return refused ? .rejected(Self.reason(posted)) : .unknown("Slack returned an ambiguous reply failure")
        }
        if truncated {
            return .truncated("Slack truncated reply part \(index + 1); complete delivery is unconfirmed. "
                + "Inspect the post before requesting a resend.")
        }
        guard posted.objectValue?["response"]?.objectValue?["ts"]?.stringValue?.isEmpty == false else {
            return .unknown("Slack reply acceptance has no message timestamp")
        }
        return nil
    }

    private func send(_ index: Int, of reply: SlackPreparedReply) async throws -> Upload {
        let upload = reply.uploads[index]
        let data: Data
        do { data = try KeptCopy.verified(URL(fileURLWithPath: upload.path)).bytes }
        catch { return .over(.unavailable(error)) }
        let sharing = OSAllocatedUnfairLock(initialState: false)
        let answer: JSONValue
        do {
            answer = try await SlackWebAPI.uploadFile(upload, data: data, channel: channel, threadTs: threadTs,
                dataRoot: dataRoot, tokenOverride: token, authorizeUpload: authorize, beforeShare: {
                    try authorize()
                    try await settled(.file(reply.ended(index, .unconfirmed("no answer came back")), trouble: nil))
                    try authorize()
                    sharing.withLock { $0 = true }
                })
        } catch {
            guard case .unknown = SlackWebAPI.notificationFailure(error), sharing.withLock({ $0 }) || (try? authorize()) != nil else {
                try await settled(.file(reply, trouble: nil))
                throw error
            }
            return .over(.unconfirmed(SlackSocketModeLoop.redact(String(describing: error))))
        }
        guard !SlackSocketModeLoop.envelopeOK(answer) else { return .over(.went) }
        let reason = Self.reason(answer)
        let status = Self.status(answer)
        let refused = sharing.withLock({ $0 }) ? (try? SlackWebAPI.isProvenMessageRejection(answer)) == true
            : Self.shut.contains(reason) || status == 429 || [400, 413].contains(status) || status == 0 && !Self.passing.contains(reason)
        guard refused else { return .over(.unconfirmed(reason)) }
        guard Self.shut.contains(reason) || status == 429 else { return .over(.withheld(reason)) }
        try await settled(.file(reply, trouble: nil))
        return .shut(reason)
    }

    private func beginning(_ begun: OSAllocatedUnfairLock<Bool>) -> @Sendable () async throws -> Void {
        let begin = beginDispatch
        return {
            try await begin()
            begun.withLock { $0 = true }
        }
    }

    private static func mayHaveLanded(_ error: Error, _ begun: OSAllocatedUnfairLock<Bool>) -> Bool {
        guard begun.withLock({ $0 }), case .unknown = SlackWebAPI.notificationFailure(error) else { return false }
        return true
    }

    private static func status(_ answer: JSONValue) -> Int {
        answer.objectValue?["response"]?.objectValue?["httpStatus"]?.exactIntegerValue ?? 0
    }

    private static func reason(_ answer: JSONValue) -> String {
        answer.objectValue?["error"]?.stringValue
            ?? answer.objectValue?["response"]?.objectValue?["error"]?.stringValue ?? "Slack gave no reason"
    }
}
