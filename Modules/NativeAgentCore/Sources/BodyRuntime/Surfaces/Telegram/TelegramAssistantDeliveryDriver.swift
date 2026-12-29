import Foundation
import CryptoKit
import NativeAgentCore
import NativeAgentShared
import SenseCore
import MindCore
import PersistenceCore
// Blueprint: | `TelegramAssistantDeliveryDriver.swift` | `TelegramAssistantDeliveryDriver`, `onDelta`, `finalize`: join before the final send, whose messages and files go in the order the reply has them, each once, a file larger than the door takes as its smaller copy; each file keeps its own ending, and one that was refused, changed or not confirmed holds back nothing and is named in the reply |

enum TelegramAssistantDeliveryOutcome: Sendable, Equatable {
    case delivered(messageId: Int?)
    case held
    case failed(reason: String)
    case outcomeUnknown(reason: String)
}

struct TelegramAssistantDeliveryState: Sendable, Equatable, Codable {
    struct Rejection: Sendable, Equatable, Codable {
        let reason: String
        let reply: String
        let imagePaths: [String]?
        let code: Int?
    }

    var reply: String
    var confirmedMessageIds: [Int] = []
    var outcomeUnknown = false
    var imagePaths: [String]? = nil
    var runs: [String]? = nil
    var noticeFiles: [Int]? = nil
    var confirmedImageCount: Int? = nil
    var endings: [CarriedFile?]? = nil
    struct SmallerCopy: Sendable, Equatable, Codable {
        let path: String
        let digest: String
    }
    var fileMessageIds: [Int?]? = nil
    var smallerCopies: [Int: SmallerCopy]? = nil
    var silent: Bool? = nil
    var lastRejection: Rejection? = nil
    var previewMessageIds: [Int]? = nil
    var previewPending: Bool? = nil

    private func notice(_ index: Int) -> String? {
        guard let paths = imagePaths, paths.indices.contains(index) else { return nil }
        return ending(index)?.note((paths[index] as NSString).lastPathComponent, door: "Telegram")
    }

    private var words: [String] { (runs ?? [reply]) + (noticeFiles ?? []).compactMap(notice) }
    func packets(after count: Int = 0) -> [[TelegramInputRichMessage]] {
        words.dropFirst(count).map(TelegramRichMessageRenderer.render)
    }

    var rejectionReason: String? {
        lastRejection?.reply == reply && lastRejection?.imagePaths == imagePaths ? lastRejection?.reason : nil
    }

    func ending(_ index: Int) -> CarriedFile? {
        endings?.dropFirst(index).first ?? (index < confirmedImageCount ?? 0 ? .went : nil)
    }

    mutating func end(_ index: Int, _ ending: CarriedFile) {
        guard let paths = imagePaths, paths.indices.contains(index) else { return }
        endings = paths.indices.map { $0 == index ? ending : self.ending($0) }
        confirmedImageCount = nil
        guard notice(index) != nil else { return }
        var runs = self.runs ?? [reply]
        while runs.count <= paths.count { runs.append("") }
        self.runs = runs
        noticeFiles = (noticeFiles ?? []) + [index]
    }

    mutating func sendAgain() {
        outcomeUnknown = false
        lastRejection = nil
        guard let paths = imagePaths, hasUnconfirmedFile else { return }
        let all = words
        var spoken = 0, kept = min(all.count, paths.count + 1)
        for (index, run) in packets().enumerated() {
            if spoken < confirmedMessageIds.count { kept = max(kept, index + 1) }
            spoken += run.count
        }
        let indexed = noticeFiles ?? []
        let older = paths.indices.filter { !indexed.contains($0) && notice($0) != nil }
        let pending = (older + indexed).suffix(all.count - kept)
        runs = Array(all.prefix(kept))
        noticeFiles = pending.filter { ending($0)?.isUnconfirmed != true }
        endings = endings?.map { $0?.isUnconfirmed == true ? nil : $0 }
    }

    mutating func readAgain(packetCount: Int) {
        if let saved = lastRejection, saved.code == nil, !outcomeUnknown,
           confirmedMessageIds.count == packetCount { lastRejection = nil }
    }

    var hasUnconfirmedFile: Bool { (imagePaths ?? []).indices.contains { ending($0)?.isUnconfirmed == true } }

    enum Status: Equatable { case preview, uncertainPreview, pending, unconfirmed, delivered }

    var status: Status {
        if isPreview { return outcomeUnknown ? .uncertainPreview : .preview }
        if outcomeUnknown { return .unconfirmed }
        guard previewMessageIds?.isEmpty ?? true, confirmedMessageIds.count == packets().joined().count,
              (imagePaths ?? []).indices.allSatisfy({ ending($0) != nil }) else { return .pending }
        return hasUnconfirmedFile ? .unconfirmed : .delivered
    }

    var isPreview: Bool { previewPending == true }
    var canResend: Bool { [.pending, .unconfirmed].contains(status) }
    var isDelivered: Bool { status == .delivered }
    var settled: Bool { [.delivered, .unconfirmed].contains(status) }
}

extension TelegramAssistantDeliveryState {
    init(answer: String, files: [TelegramReplyFile], silent: Bool? = nil) {
        self.init(reply: TelegramRichMessageRenderer.sanitize(TelegramRichMessageRenderer.stripBoldMarkers(answer)), silent: silent)
        var paths: [String] = [], runs = [""]
        for passage in TranscriptPlace.passages(reply, places: files.map(\.wordsBefore)) {
            switch passage {
            case .words(let words): runs[paths.count] = words
            case .thing(let index):
                paths.append(files[index].path)
                runs.append("")
            }
        }
        self.imagePaths = paths
        self.runs = paths.isEmpty ? nil : runs
    }
}

actor TelegramAssistantDeliveryDriver {
    typealias FailureRecorder = @Sendable (_ redactedError: String) async -> Void
    typealias PersistDelivery = @Sendable (TelegramAssistantDeliveryState) async throws -> Void

    private let token: String
    private let turn: Turn?
    private let destination: TelegramDestination
    private let draftId: Int
    private let silent: Bool
    private let recordFailure: FailureRecorder
    private let persistDelivery: PersistDelivery
    private let sendFile: @Sendable (String, Data) async throws -> Int
    private let holdDelivery: @Sendable () async throws -> Bool

    private var terminal = false
    private var draftsUnavailable = false
    private var pendingRichText: String?
    private var accumulatedText = ""
    private var richDraftFlush: Task<Void, Never>?
    private var groupDelivery: TelegramAssistantDeliveryState?
    private var renderedGroupPackets: [Int: TelegramInputRichMessage] = [:]

    init(
        token: String,
        destination: TelegramDestination,
        draftKey: String,
        turn: Turn?,
        savedDelivery: TelegramAssistantDeliveryState? = nil,
        silent: Bool,
        recordFailure: @escaping FailureRecorder = { _ in },
        persistDelivery: @escaping PersistDelivery,
        holdDelivery: @escaping @Sendable () async throws -> Bool,
        sendFile: @escaping @Sendable (String, Data) async throws -> Int
    ) {
        self.token = token
        self.turn = turn
        self.destination = destination
        self.draftId = Self.draftId(for: draftKey)
        self.groupDelivery = savedDelivery
        self.draftsUnavailable = savedDelivery?.outcomeUnknown == true
        self.silent = silent
        self.recordFailure = recordFailure
        self.persistDelivery = persistDelivery
        self.holdDelivery = holdDelivery
        self.sendFile = sendFile
    }

    private func sendRichFinal(_ destination: TelegramDestination, _ richMessage: TelegramInputRichMessage) async throws -> Int {
        try await TelegramPollLoop.sendRichMessage(token, destination, richMessage, silent: silent)
    }

    func onDelta(_ chunk: String) async {
        guard !terminal, !draftsUnavailable, !chunk.isEmpty else { return }
        accumulatedText += chunk
        pendingRichText = accumulatedText
        scheduleRichDraftFlush()
    }

    private func scheduleRichDraftFlush() {
        guard richDraftFlush == nil else { return }
        richDraftFlush = Task { [weak self] in
            await self?.flushRichDrafts()
        }
    }

    private func flushRichDrafts() async {
        while pendingRichText != nil, !terminal, !draftsUnavailable {
            guard let text = pendingRichText else { break }
            pendingRichText = nil
            let safeText = TelegramRichMessageRenderer.sanitize(TelegramRichMessageRenderer.stripBoldMarkers(text))
            let packets = TelegramRichMessageRenderer.render(safeText)
            guard let rich = packets.last else { continue }
            do {
                if try await holdDelivery() { draftsUnavailable = true; break }
                guard !terminal else { break }
                if destination.chatId > 0 {
                    try await TelegramPollLoop.defaultSendRichMessageDraft(token, destination, draftId, rich)
                    tracePreviewAccepted(characters: safeText.count)
                } else {
                    try await publishGroupPreview(safeText, packets: packets)
                }
            } catch {
                guard !terminal, !Task.isCancelled else { break }
                draftsUnavailable = true
                await reportFailure(step: "rich draft", error: error)
                break
            }
        }
        richDraftFlush = nil
    }

    private func finishRichDrafts() async {
        pendingRichText = nil
        if destination.chatId > 0 { richDraftFlush?.cancel() }
        await richDraftFlush?.value
        richDraftFlush = nil
    }

    private func publishGroupPreview(_ text: String, packets: [TelegramInputRichMessage]) async throws {
        var delivery = groupDelivery ?? TelegramAssistantDeliveryState(reply: text)
        delivery.reply = text
        delivery.previewPending = true
        for (index, packet) in packets.enumerated() {
            guard !terminal else { break }
            if try await holdDelivery() { break }
            guard !terminal else { break }
            if let id = delivery.previewMessageIds?.dropFirst(index).first {
                if renderedGroupPackets[id] == packet { continue }
                try await TelegramPollLoop.defaultEditRichMessage(token, destination, id, packet)
                renderedGroupPackets[id] = packet
                tracePreviewAccepted(characters: text.count)
            } else {
                delivery.outcomeUnknown = true
                groupDelivery = delivery
                try await persistDelivery(delivery)
                if terminal {
                    delivery.outcomeUnknown = false
                    groupDelivery = delivery
                    try await persistDelivery(delivery)
                    break
                }
                let id: Int
                do { id = try await sendRichFinal(destination, packet) }
                catch {
                    if Self.isKnownNotDelivered(error) {
                        delivery.outcomeUnknown = false
                        groupDelivery = delivery
                        try await persistDelivery(delivery)
                    }
                    throw error
                }
                tracePreviewAccepted(characters: text.count)
                delivery.previewMessageIds = (delivery.previewMessageIds ?? []) + [id]
                renderedGroupPackets[id] = packet
                delivery.outcomeUnknown = false
                groupDelivery = delivery
                try await persistDelivery(delivery)
            }
        }
        groupDelivery = delivery
    }

    private func tracePreviewAccepted(characters: Int) {
        guard let turn else { return }
        TurnTraceBus.fire(TurnTraceEvent(turnId: turn.id, kind: "surface.previewAccepted",
            sessionId: turn.verifiedSessionID, surface: "telegram", payload: .object([
                "characters": .int(Int64(characters)),
                "previewKind": .string(destination.chatId > 0 ? "private_draft" : "group_message")
            ]), turn: turn))
    }

    func finalize(
        reply: String,
        files: [TelegramReplyFile] = [],
        savedDelivery: TelegramAssistantDeliveryState? = nil,
        resendUnknown: Bool = false
    ) async -> TelegramAssistantDeliveryOutcome {
        guard !terminal else {
            return .outcomeUnknown(reason: "assistant delivery was already terminal")
        }
        terminal = true
        await finishRichDrafts()
        if savedDelivery?.isPreview == true { return .held }
        let answer = savedDelivery ?? TelegramAssistantDeliveryState(answer: reply, files: files)
        var packets = answer.packets()
        let packetCount = packets.joined().count
        guard packetCount > 0 || answer.imagePaths?.isEmpty == false else {
            return .failed(reason: "reply contained no safe user-visible content")
        }
        var delivery = savedDelivery ?? groupDelivery ?? answer
        if savedDelivery == nil {
            delivery.reply = answer.reply
            delivery.imagePaths = answer.imagePaths
            delivery.runs = answer.runs
            delivery.previewPending = false
        }
        delivery.readAgain(packetCount: packetCount)
        guard delivery.confirmedMessageIds.count <= packetCount,
              (0...(delivery.imagePaths?.count ?? 0)).contains(delivery.confirmedImageCount ?? 0) else {
            return .failed(reason: "saved reply delivery is inconsistent; check the Mac error log")
        }
        do {
            try await persistDelivery(delivery)
            if !resendUnknown, let reason = delivery.rejectionReason { return .failed(reason: reason) }
            guard !delivery.outcomeUnknown || resendUnknown else {
                return .outcomeUnknown(reason: "use /retry resend to resend the unconfirmed part; it may arrive twice")
            }
            if resendUnknown {
                delivery.sendAgain()
                packets = delivery.packets()
                try await persistDelivery(delivery)
            }
            if try await holdDelivery() { return .held }
            var before = 0, stretch = 0
            while stretch < max(packets.count, delivery.imagePaths?.count ?? 0) {
                defer { stretch += 1 }
                let messages = packets.dropFirst(stretch).first ?? []
                for (offset, message) in messages.enumerated() where before + offset >= delivery.confirmedMessageIds.count {
                    let preview = stretch == 0 ? delivery.previewMessageIds?.dropFirst(offset).first : nil
                    guard try await deliverWords(message, over: preview, &delivery) else { return .held }
                }
                before += messages.count
                if stretch == 0 { try await closePreviews(past: messages.count, &delivery) }
                guard let paths = delivery.imagePaths, paths.indices.contains(stretch), delivery.ending(stretch) == nil else { continue }
                guard try await deliverFile(stretch, at: paths[stretch], &delivery) else { return .held }
                packets += delivery.packets(after: packets.count)
            }
            guard !delivery.hasUnconfirmedFile else {
                return .outcomeUnknown(reason: "Telegram didn't confirm a file; use /retry resend to send it again; it may arrive twice")
            }
            return .delivered(messageId: delivery.confirmedMessageIds.last)
        } catch {
            await reportFailure(step: "rich final", error: error)
            if let reason = delivery.rejectionReason { return .failed(reason: reason) }
            if !delivery.outcomeUnknown {
                return .failed(reason: "reply delivery failed; use /retry resend to deliver the saved answer")
            }
            return .outcomeUnknown(reason: "\(Self.safeReason(error)); use /retry resend to resend the unconfirmed part; it may arrive twice")
        }
    }

    private func deliverWords(_ message: TelegramInputRichMessage, over preview: Int?,
                              _ delivery: inout TelegramAssistantDeliveryState) async throws -> Bool {
        delivery.outcomeUnknown = true
        try await persistDelivery(delivery)
        if try await holdDelivery() {
            delivery.outcomeUnknown = false
            try await persistDelivery(delivery)
            return false
        }
        let messageId: Int
        do {
            if let preview {
                try await TelegramPollLoop.defaultEditRichMessage(token, destination, preview, message)
                messageId = preview
            } else {
                messageId = try await sendRichFinal(destination, message)
            }
        } catch {
            try await recordRejection(error, delivery: &delivery)
            throw error
        }
        var confirmed = delivery
        confirmed.confirmedMessageIds.append(messageId)
        confirmed.outcomeUnknown = false
        try await persistDelivery(confirmed)
        delivery = confirmed
        return true
    }

    private func closePreviews(past kept: Int, _ delivery: inout TelegramAssistantDeliveryState) async throws {
        while let ids = delivery.previewMessageIds, ids.count > kept, let id = ids.last {
            try await TelegramPollLoop.defaultDeleteMessage(token, destination.chatId, id)
            delivery.previewMessageIds = Array(ids.dropLast())
            try await persistDelivery(delivery)
        }
        if delivery.previewMessageIds != nil {
            delivery.previewMessageIds = nil
            try await persistDelivery(delivery)
        }
    }

    static let largestFile = 50_000_000

    private func deliverFile(_ index: Int, at path: String, _ delivery: inout TelegramAssistantDeliveryState) async throws -> Bool {
        if try await holdDelivery() { return false }
        let whole = URL(fileURLWithPath: path)
        let file: (url: URL, bytes: Data, digest: String)?
        do {
            let going = try await KeptCopy.fitting(whole, within: Self.largestFile)
            file = try going.map { url in
                let (bytes, digest) = try KeptCopy.verified(url)
                return (url, bytes, digest)
            }
        } catch {
            await reportFailure(step: "file", error: error)
            delivery.end(index, .unavailable(error))
            try await persistDelivery(delivery)
            return true
        }
        var smaller: TelegramAssistantDeliveryState.SmallerCopy?
        var ending: CarriedFile, sentAs: Int?
        if let (going, bytes, digest) = file {
            ending = going == whole ? .went : .smaller
            var sending = delivery
            sending.end(index, .unconfirmed("no answer came back"))
            try await persistDelivery(sending)
            if ending == .smaller { smaller = .init(path: going.path, digest: digest) }
            do { sentAs = try await sendFile(going.path, bytes) }
            catch {
                await reportFailure(step: "file", error: error)
                let failure = error as? TelegramAPIFailure
                if failure?.refusesChat ?? Self.isKnownNotDelivered(error) {
                    try await persistDelivery(delivery)
                    try await recordRejection(error, delivery: &delivery)
                    throw error
                }
                let reason = TurnPresentationReducer.sanitized(String(describing: error)) ?? "delivery failed"
                ending = failure?.refusesFile == true ? .withheld(reason) : .unconfirmed(reason)
            }
        } else {
            ending = .withheld("it is over \(Self.largestFile / 1_000_000) MB, more than Telegram takes from me, and it has no smaller form")
        }
        var over = delivery
        over.end(index, ending)
        if let sentAs {
            if let smaller {
                if over.smallerCopies == nil { over.smallerCopies = [:] }
                over.smallerCopies?[sentAs] = smaller
            }
            over.fileMessageIds = (delivery.imagePaths ?? []).indices.map { $0 == index ? sentAs : delivery.fileMessageIds?.dropFirst($0).first ?? nil }
        }
        try await persistDelivery(over)
        delivery = over
        if ending.isUnconfirmed { try Task.checkCancellation() }
        return true
    }

    private func recordRejection(_ error: Error, delivery: inout TelegramAssistantDeliveryState) async throws {
        guard Self.isKnownNotDelivered(error) else { return }
        var rejected = delivery
        rejected.outcomeUnknown = false
        if let failure = error as? TelegramAPIFailure,
           (failure.httpStatus ?? 0) < 500, (failure.errorCode ?? 0) < 500 {
            let reason = TurnPresentationReducer.sanitized(String(describing: failure)) ?? "delivery failed"
            rejected.lastRejection = .init(
                reason: "Reply rejected before acceptance: \(reason). Use /retry resend to deliver the saved answer.",
                reply: rejected.reply, imagePaths: rejected.imagePaths, code: failure.errorCode ?? failure.httpStatus)
        }
        try await persistDelivery(rejected)
        delivery = rejected
    }

    func stop() async {
        terminal = true
        await finishRichDrafts()
    }

    private func reportFailure(step: String, error: Error) async {
        await recordFailure(
            "Telegram assistant \(step) failed for chat \(destination.chatId): "
                + (TurnPresentationReducer.sanitized(String(describing: error)) ?? "delivery failed")
        )
    }

    static func isKnownNotDelivered(_ error: Error) -> Bool {
        TelegramAPIFailure.isKnownNotDelivered(error)
    }

    private static func safeReason(_ error: Error) -> String {
        let dropped: Set<Int> = [
            NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet,
        ]
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && dropped.contains(nsError.code)
            ? "the connection dropped"
            : "Telegram didn't confirm it"
    }

    private static func draftId(for key: String) -> Int {
        let value = SHA256.hash(data: Data(key.utf8)).prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return max(1, Int(value & 0x7FFF_FFFF))
    }
}
