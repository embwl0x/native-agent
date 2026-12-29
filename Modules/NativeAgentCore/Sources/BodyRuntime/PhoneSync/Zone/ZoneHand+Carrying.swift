import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ZoneHand+Carrying.swift` | Everything else this Mac sends a phone goes as a letter in the zone; how a turn ended is written on the message it answers, words too long for it whole in a file under it, and an answer is accepted once its conversation is saved in the zone, and an alert is its letter and the record iOS shows it from |

extension ZoneHand {
    private static let letterKinds: Set<String> = ["notification", "icloud_action_response", PhoneRequest.messageKind,
                                                    NAPairingConfirmation.messageKind, KnownWord.messageKind]
    private static let endingKinds: Set<String> = ["reply", "final", "codex_completion", "error", "cancelled", "incomplete", "rejection"]
    private static let withFile = "file"
    static let letterLife: TimeInterval = 7 * 24 * 60 * 60

    func carry(_ message: BridgeMessage) async throws {
        guard let road = try await currentRoad() else { throw await sync.bridge.zoneRefusal }
        let kind = message.metadata?["kind"] ?? "reply"
        if kind == PhoneRequest.messageKind, !message.verifySignature(secret: road.secret) { throw DeviceSyncError.conflict }
        guard Self.letterKinds.contains(kind) else {
            let isNoted = try await noteHowItEnded(message, kind, road)
            guard Self.endingKinds.contains(kind), let session = message.sessionID else { return }
            if !isNoted { guard try await sync.owner.transcripts.readSessionIdentity(session) != nil else { return } }
            return try await whenLaid(session)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("letter-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let things = try ZoneLetter.things(for: message, pen: .agent, secret: road.secret, in: folder)
        do { try await road.transport.saveZone(things, in: road.zone, rings: true) }
        catch ZoneFailure.missing {
            try await layAgain(road)
            try await road.transport.saveZone(things, in: road.zone, rings: true)
        }
        if var letter = things.last {
            if kind != PhoneRequest.messageKind { letter.body = things.count > 1 ? Self.withFile : "" }
            try road.store.put([letter])
        }
        if kind == "notification" {
            try await road.transport.postAlert(for: message, pairing: road.secret, agentName: NotificationDefaults.agentDisplayName(dataRoot: sync.dataRoot))
        }
    }

    private func whenLaid(_ session: String) async throws {
        guard isRunning else { throw CancellationError() }
        changed(session: session)
        try await withCheckedThrowingContinuation { waiting[session, default: []].append($0) }
    }

    func failWaiting(_ error: any Error) {
        let all = waiting.values.flatMap { $0 }
        waiting = [:]
        for one in all { one.resume(throwing: error) }
    }

    private func noteHowItEnded(_ message: BridgeMessage, _ kind: String, _ road: Road) async throws -> Bool {
        guard let id = message.correlationID, try road.store.laid(message: id) != nil else { return false }
        let metadata = message.metadata ?? [:]
        var ending: ZoneMessage.Ending?, joined: String?
        switch kind {
        case "error", "cancelled", "incomplete", "rejection":
            guard metadata["uncheckpointedEnding"] == "true" || kind == "rejection" || metadata["reason"] != nil else { return true }
            ending = .init(state: kind, words: metadata["errorDetail"] ?? message.text, needs: metadata["needs"])
        case "final" where metadata["readBy"] != nil: joined = metadata["readBy"]
        case "final" where metadata["silence"] != nil: ending = .init(state: "silent", words: "")
        case "reply", "final":
            guard let session = message.sessionID, ["", id].contains(metadata["canonicalAnswerRunId"] ?? "") else { return true }
            if try await TurnRunner.savedReply(dataRoot: sync.dataRoot, sessionId: session, runId: id) == nil {
                ending = .init(state: "incomplete", words: message.text)
            }
        default: return true
        }
        guard let known = try road.store.laid(message: id), let session = known.session else { return false }
        var laid = known.laid, extra = laid.extra ?? ZoneMessage()
        if ending == nil, joined == nil, extra.times.finished != nil || live[id] != nil { return true }
        if var ended = ending {
            let (start, whole) = try PhoneRow.kept(ended.words, of: laid.name, in: wholeWords)
            if let whole { try attach(whole, to: &extra, of: laid.name, road) }
            ended.words = start
            ended.file = whole?.id
            extra.ending = ended
        }
        extra.joined = joined ?? extra.joined
        extra.times.finished = Date()
        laid.extra = extra
        laid.digest = ZoneStore.Laid.owed
        try road.store.noteLaid([laid], in: session)
        changed(session: session)
        return true
    }

    func clearOldLetters(_ road: Road) async throws {
        let aged = try road.store.things(.letter, pen: .agent)
            .filter { Date().timeIntervalSince($0.at) > Self.letterLife && !Self.requestLetter($0) }
        guard !aged.isEmpty else { return }
        try await importRequests(road)
        let waiting = try Asked.at(sync.dataRoot).rows([.phoneRequest], where: "open", answers: false)
        let protected = Set(waiting.map { ZoneName.letter($0.row.key) })
        let old = aged.filter { !protected.contains($0.name) }.prefix(100)
            .flatMap { $0.body == Self.withFile ? [$0.name, ZoneName.file(0, of: $0.name)] : [$0.name] }
        guard !old.isEmpty else { return }
        try await road.transport.saveZone([], removing: old, in: road.zone)
        try road.store.remove(old)
    }
}
