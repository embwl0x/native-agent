import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TurnRunner+Asked.swift` | `TurnRunner`; A conversation holds one card for one question: the newest asking takes the place of every earlier one still open, each naming the card that took its place, or gives its continuation to the one being answered now; the card and what gives way to it are one write, and a repeated filing of the same card keeps it |

extension TurnRunner {
    private struct Asked {
        let row: HistoryChatMessage
        var metadata: [String: JSONValue]
        var card: InlineInteraction

        var question: String { card.question(in: metadata) }
        var isOpen: Bool { card.state.isOpen || card.state.isRetryable }

        mutating func takeContinuation(of newer: InlineInteraction, in facts: [String: JSONValue]) {
            guard let continuation = newer.continuation, continuation.state == .waiting else { return }
            card.continuation = continuation
            card.declineConsequence = newer.declineConsequence
            for origin in ["envelope", "raisingDispatchReceiptId"] { metadata[origin] = facts[origin] }
        }

        func kept() throws -> (over: HistoryChatMessage, now: [String: JSONValue]) {
            try saved(metadata.merging([InlineInteractionWire.metadataKey: TurnRunner.encoded(card)]) { $1 })
        }

        func gone(to newer: String) throws -> (over: HistoryChatMessage, now: [String: JSONValue]) {
            var card = self.card
            card.state = .superseded
            card.replacedBy = newer
            card.revision += 1
            card.continuation?.state = .invalidated
            return try saved(TurnRunner.receipted(card, in: metadata))
        }

        private func saved(_ metadata: [String: JSONValue]) throws -> (over: HistoryChatMessage, now: [String: JSONValue]) {
            var fields = try row.opened()
            fields["metadata"] = .object(metadata)
            return (row, fields)
        }
    }

    @discardableResult
    @concurrent package static func appendTranscriptRow(_ row: JSONValue, raisedBy receipt: String? = nil,
                                            to path: URL, turn: Turn? = nil) async throws -> (card: InlineInteraction?, changed: Bool) {
        guard let metadata = row.objectValue?["metadata"]?.objectValue,
              metadata["kind"] == .string(InlineInteractionWire.transcriptKind) else {
            try await DurableFiles.withFileLock(path) { () async throws -> Void in
                try await CrossedMessage.append(UndoEndings.join(row, at: path, turn: turn), at: path, turn: turn)
                UndoEndings.committed(row, at: path, turn: turn)
            }
            return (nil, true)
        }
        let lifeID = try DataRootLife.current(in: root(of: path))
        let filed = try await DurableFiles.withFileLock(path) { () async throws -> (card: InlineInteraction?, changed: Bool, gaveWay: [String]) in
            let joined = try UndoEndings.join(row, at: path, turn: turn)
            let result = try await fileCard(joined, metadata: joined.objectValue?["metadata"]?.objectValue ?? metadata,
                                            raisedBy: receipt, to: path, lifeID: lifeID)
            UndoEndings.committed(row, at: path, turn: turn)
            return result
        }
        await settle { await letGo(filed.gaveWay, at: path) }
        return (filed.card, filed.changed)
    }

    @concurrent static func keepNewestAskings(at path: URL) async throws {
        let lifeID = try DataRootLife.current(in: root(of: path))
        let gaveWay = try await DurableFiles.withFileLock(path) { () async throws -> [String] in
            let read = try await StandingTranscripts.saved(at: path)
            var changes: [(over: HistoryChatMessage, now: [String: JSONValue])] = [], gaveWay: [String] = []
            let open = try askings(read, at: path, lifeID: lifeID).filter(\.isOpen)
            for asked in Dictionary(grouping: open, by: \.question).values where asked.count > 1 {
                guard let newest = asked.last else { continue }
                var standing = asked.last(where: { $0.card.state == .running }) ?? newest
                if standing.card.id != newest.card.id {
                    standing.takeContinuation(of: newest.card, in: newest.metadata)
                    changes.append(try standing.kept())
                }
                for older in asked where older.card.id != standing.card.id && older.card.state != .running {
                    changes.append(try older.gone(to: standing.card.id))
                    gaveWay.append(older.card.id)
                }
            }
            try await read.note(changes)
            return gaveWay
        }
        await settle { await letGo(gaveWay, at: path) }
    }

    private static func root(of path: URL) -> URL {
        path.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private static func fileCard(_ row: JSONValue, metadata: [String: JSONValue], raisedBy receipt: String?, to path: URL,
                                 lifeID: String) async throws -> (card: InlineInteraction?, changed: Bool, gaveWay: [String]) {
        guard var card = try checkedInlineInteraction(in: row, lifeID: lifeID), case .object(var fields) = row else {
            try await ContactThread.append(row, to: path)
            return (nil, true, [])
        }
        let read = try await StandingTranscripts.saved(at: path)
        let receipt = receipt.flatMap { $0.isEmpty ? nil : $0 }
        var facts = metadata, added: JSONValue?, changes: [(over: HistoryChatMessage, now: [String: JSONValue])] = [], taken = false
        if card.receiptIDs == nil, let receipt {
            card.receiptIDs = [receipt]
            facts["raisingDispatchReceiptId"] = .string(receipt)
            facts[InlineInteractionWire.metadataKey] = try encoded(card)
        }
        let held = try askings(read, at: path, lifeID: lifeID), question = card.question(in: metadata)
        let open = held.filter { $0.isOpen && $0.question == question }
        if var standing = held.last(where: { $0.card.id == card.id }) ?? open.last(where: { $0.card.state == .running }) {
            let before = standing.card
            if standing.card.id != card.id { standing.takeContinuation(of: card, in: facts) }
            if let receipt, !(standing.card.receiptIDs ?? []).contains(receipt) {
                standing.card.receiptIDs = (standing.card.receiptIDs ?? []) + [receipt]
            }
            taken = standing.card.continuation != before.continuation
            if standing.card != before { changes.append(try standing.kept()) }
            card = standing.card
            if metadata["toolInvocationId"] != nil {
                var pointing = metadata
                pointing["kind"] = .string(ChatTranscriptToolMessageKind.toolUse)
                pointing.removeValue(forKey: InlineInteractionWire.metadataKey)
                pointing["interactionId"] = .string(card.id)
                fields["metadata"] = .object(pointing)
                added = .object(fields)
            }
        } else {
            fields["metadata"] = .object(facts)
            added = .object(fields)
        }
        let stands = card.state.isOpen || card.state.isRetryable
        let gaveWay = open.filter { stands && $0.card.id != card.id && $0.card.state != .running }
        for older in gaveWay { changes.append(try older.gone(to: card.id)) }
        try await read.note(changes, adding: added)
        return (card, added != nil || taken, gaveWay.map(\.card.id))
    }

    private static func letGo(_ gaveWay: [String], at path: URL) async {
        guard !gaveWay.isEmpty else { return }
        let session = path.deletingPathExtension().lastPathComponent, dataRoot = root(of: path)
        for id in gaveWay {
            await ForPerson.recordAnswer(dataRoot, "interaction:" + id, evidence: nil, letGo: .cancelled).value
            await ApprovalChatCards.publishInteractionChange(id: id, sessionID: session, dataRoot: dataRoot)
        }
        InlineInteractionDelivery.notify(sessionID: session, dataRoot: dataRoot)
    }

    static func encoded(_ card: InlineInteraction) throws -> JSONValue {
        guard let payload = InlineInteractionNeed.encode(card) else {
            throw ChatOrchestrationError.underlying("The interaction card could not be encoded; no card was filed.")
        }
        return payload
    }

    private static func askings(_ read: StandingTranscripts.Saved, at path: URL, lifeID: String) throws -> [Asked] {
        try read.rows.enumerated().compactMap { index, message in
            guard message.isCard else { return nil }
            let row = try message.opened()
            do {
                return try checkedInlineInteraction(in: .object(row), lifeID: lifeID).map {
                    Asked(row: message, metadata: JSONValue.objectOrEmpty(row["metadata"]), card: $0)
                }
            } catch {
                let rowID = row["id"]?.stringValue ?? "row-\(index + 1)"
                nativeLog("[interaction] card row %@ of %@ does not read and is left out when asks are matched: %@", rowID, path.lastPathComponent,
                          error.localizedDescription)
                return nil
            }
        }
    }

    static func choiceSubject(_ card: InlineInteraction) throws -> JSONValue? {
        guard card.kind == .choose else { return nil }
        struct Subject: Encodable {
            let question: String
            let options: [InlineInteraction.Option]
        }
        let encoder = InlineInteractionWire.encoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(Subject(question: card.title,
            options: card.options.sorted { $0.id < $1.id }))
        return .string(SHA256Hex.of(bytes))
    }
}
