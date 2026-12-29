import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `HeldSends+Silence.swift` | Offer each unanswered send to the agent once: a recent one by itself, older ones together by contact. |

extension HeldSend {
    static let openMark = "awaited", overdueMark = "unanswered"
    static let openMarks: Set<String> = [openMark, overdueMark]

    func overdue(at now: Date) -> Bool {
        guard awaited, let sent, sent.byPerson != true else { return false }
        return now.timeIntervalSince(sent.at) >= HeldSends.silenceReview.lowerBound
    }

    func silenceUnreviewed(at now: Date) -> Bool {
        guard overdue(at: now), let sent else { return false }
        return now.timeIntervalSince(sent.at) < HeldSends.silenceReview.upperBound || offered == nil
    }
}

extension HeldSends {
    static let silenceReview: Range<TimeInterval> = 3600..<(8 * 86_400)
    static let silenceOnce = "silence:"
    private static let silencesOnce = "silences:"

    func reviewSilence(contact: String? = nil) async {
        await passOver()
        do {
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            var rows: [AgentConversationRecord]?
            var older: [HeldSend] = []
            for name in names where name.hasSuffix(".jsonl") {
                let record = read(String(name.dropLast(6)))
                guard record.awaited, let sent = record.sent, sent.byPerson != true,
                      contact == nil || sent.contact == contact else { continue }
                if rows == nil { rows = try AgentConversationStore(dataRoot: dataRoot).records(reconcilingApprovals: false) }
                guard let row = rows?.first(where: { $0.id == sent.row && $0.agent == sent.contact }) else { continue }
                do {
                    if Date().timeIntervalSince(sent.at) < Self.silenceReview.upperBound {
                        try await offerSilence(record, row: row)
                    } else if contact == nil, record.offered == nil, try awaited(record, row: row) != nil {
                        older.append(record)
                    }
                } catch { nativeLog("Unanswered send %@ could not be offered: %@", record.id, error.localizedDescription) }
            }
            try await offerOlder(older)
        } catch CocoaError.fileReadNoSuchFile {
        } catch {
            nativeLog("Unanswered contact sends could not be reviewed: %@", error.localizedDescription)
        }
    }

    private struct Awaited {
        let sent: HeldSend.Line
        let exchange: AgentConversationExchange?
        let scope: String
        let contact: String
    }

    private func awaited(_ record: HeldSend, row: AgentConversationRecord) throws -> Awaited? {
        guard record.awaited, let sent = record.sent, sent.byPerson != true, let scope = sent.scope,
              let contact = sent.contact, contact.hasPrefix("peer:"), row.agent == contact, sent.row == row.id,
              row.stop?.detail != DataRootLife.stoppedReason, try DataRootLife.isCurrent(row.lifeID, in: dataRoot),
              !Carries.holds(record.id, root: dataRoot.standardizedFileURL.resolvingSymlinksInPath().path),
              row.operationID != record.id || !AgentConversationRunning.shared.watched(row.id) else { return nil }
        let exchange = row.exchanges?.first { $0.id == record.id }
        guard exchange?.replied != true, exchange?.expectsReply != false, exchange?.byPerson != true,
              exchange?.phase != "stopped", exchange?.status != DataRootLife.stoppedReason else { return nil }
        return Awaited(sent: sent, exchange: exchange, scope: scope, contact: contact)
    }

    private func offerOlder(_ records: [HeldSend]) async throws {
        let store = ExperienceStore.at(dataRoot)
        var fresh: [HeldSend] = [], open: [String: [HeldSend]] = [:]
        for record in records {
            let once = Self.silenceOnce + record.id
            if try await store.experience(Happening.id(once: once)) != nil { try mark("offered", record.id, by: once) }
            else if let batch = record.batched?.by { open[batch, default: []].append(record) }
            else { fresh.append(record) }
        }
        for (once, sends) in open.sorted(by: { $0.key < $1.key }) { try await offerBatch(once, sends) }
        guard open.isEmpty, !fresh.isEmpty else { return }
        let once = Self.silencesOnce + UUID().uuidString.lowercased()
        let shown = batch(fresh).shown
        for record in shown { try mark("batched", record.id, by: once) }
        try await offerBatch(once, shown, more: fresh.count - shown.count)
    }

    private func offerBatch(_ once: String, _ sends: [HeldSend], more: Int = 0) async throws {
        if try await ExperienceStore.at(dataRoot).experience(Happening.id(once: once)) == nil {
            let people = Dictionary(grouping: sends) { $0.sent?.name ?? $0.sent?.contact ?? "" }.mapValues(\.count)
                .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                .map { "\($0.key) (\($0.value))" }.joined(separator: ", ")
            let lines = batch(sends).lines + (more > 0 ? ["+\(more) more, told another time; they are in Ongoing work now."] : [])
            try await Attention.postChecked(Happening(.returned, subject: "contacts:unanswered", door: "contacts",
                words: "\(sends.count) older message\(sends.count == 1 ? "" : "s") of yours never got an answer: " + people + ".",
                once: once, shows: lines.joined(separator: "\n")), dataRoot: dataRoot)
        }
        for record in sends { try mark("offered", record.id, by: once) }
    }

    private func batch(_ sends: [HeldSend]) -> (lines: [String], shown: [HeldSend]) {
        var lines = ["Nothing was resent, released or judged. For each: read it, then follow up, or release it with "
            + "app {action:\"agent.cancel\", args:{agent, exchange}}. All of them are in Ongoing work: app {page:\"home\", item:\"desk\"}."]
        var room = Happening.showsLimit - 200 - lines[0].count, shown: [HeldSend] = []
        let contacts = Dictionary(grouping: sends) { $0.sent?.contact ?? "" }
            .sorted { $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count }
        for (contact, sends) in contacts {
            let heading = "\(sends.first?.sent?.name ?? contact) · app {action:\"agent.read\", args:{agent:\"\(contact)\", exchange}}"
            var listed: [String] = []
            for record in sends.sorted(by: { ($0.sent?.at ?? .distantPast) < ($1.sent?.at ?? .distantPast) }) {
                let day = NativeTimestampFormat.fractionalZulu(record.sent?.at ?? .distantPast).prefix(10)
                let origin = record.sent?.scope.map { " · from conversation " + $0 } ?? ""
                let question = asked(record).map { " · asked " + AgentScreen.clip($0, 60) } ?? ""
                let line = "  \(day) · exchange \(record.id)\(origin)\(question)"
                let cost = line.count + 1 + (listed.isEmpty ? heading.count + 1 : 0)
                guard cost <= room else { continue }
                room -= cost
                listed.append(line)
                shown.append(record)
            }
            if !listed.isEmpty { lines += [heading] + listed }
        }
        return (lines, shown)
    }

    private func mark(_ event: String, _ id: String, by once: String) throws {
        try append(id) { now in
            guard now.awaited, now.sent != nil, now.offered == nil, event != "batched" || now.batched == nil else { return (nil, ()) }
            var line = HeldSend.Line(event)
            line.by = once
            return (line, ())
        }
    }

    func considered(_ ids: [String], at now: Date) {
        for id in ids {
            let record = read(id)
            guard record.offered == nil, record.silenceUnreviewed(at: now),
                  record.sent.map({ now.timeIntervalSince($0.at) >= Self.silenceReview.upperBound }) == true else { continue }
            do { try mark("offered", id, by: "work") }
            catch { nativeLog("Unanswered send %@ was read but not recorded as considered: %@", id, error.localizedDescription) }
        }
    }

    func offerSilence(_ record: HeldSend, row: AgentConversationRecord, sourceEnded: Bool = false) async throws {
        guard let open = try awaited(record, row: row) else { return }
        let (sent, exchange, scope, contact) = (open.sent, open.exchange, open.scope, open.contact)
        let age = Date().timeIntervalSince(exchange?.sentAt ?? sent.at)
        guard age >= 0, sourceEnded ? record.offered == nil : age < Self.silenceReview.upperBound else { return }
        let once = Self.silenceOnce + record.id
        let store = ExperienceStore.at(dataRoot)
        guard try await store.experience(Happening.id(once: once)) == nil else { return }
        let owner = String(contact.dropFirst(5))
        guard sourceEnded || age >= Self.silenceReview.lowerBound else { return }
        let original = try await store.experience(record.id)
        let accepted = original?.owes["accept"]
        let delivery: String
        if let exchange, let at = AgentConversationDelivery.deliveredAt(exchange, in: row) {
            delivery = "Delivered at \(at)."
        } else if exchange?.reachedRecipient == true || (accepted?.phase == .accepted && accepted?.evidence == .init(source: "agents/conversations", id: row.id)) {
            delivery = "Recipient acceptance recorded."
        } else if exchange?.status == "held" {
            delivery = "Held for pickup. No confirmed delivery."
        } else {
            delivery = "Delivery unconfirmed."
        }
        let elapsed = age >= 3600 ? "\(Int(age / 3600))h \(Int(age / 60) % 60)m" : "\(Int(age))s"
        var evidence = [delivery]
        if original?.steeredBy == [], let question = sent.text {
            evidence.append("You asked: " + question.replacingOccurrences(of: "``", with: "`\\`", options: .literal))
        }
        evidence.append("Check: " + Self.readCall(record.id, agent: contact))
        evidence.append("Decide whether to follow up or release: app {action:\"agent.cancel\", args:{agent:\"\(contact)\", exchange:\"\(record.id)\"}}")
        var news = Happening(.returned, subject: "conversation:" + row.id, door: "contact:" + owner,
            words: "No answer from \(sent.name ?? owner) after \(elapsed). Nothing was resent.",
            once: once, route: scope, reply: sent.reply, shows: evidence.joined(separator: "\n"), cause: record.id)
        news.ownWork = sent.ownWork
        let latest = read(record.id)
        guard latest.awaited, latest.sent != nil else { return }
        if await ContactReturns.shared.post(news, dataRoot: dataRoot) { try mark("offered", record.id, by: once) }
    }
}
