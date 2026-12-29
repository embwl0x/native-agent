import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `GrantedSenses+Letters.swift` | Mail's own index and Messages through its own reader, as the granted senses hold them: what came in lately, each with its sender as the one who said it, its own id, the address it came from and what it answers |

extension GrantedSenses {
    static func sent(header: String?, from: String?) -> ActConsequences.Change? {
        guard let header = header.map(Happening.Letter.named)?.trimmedNonEmpty,
              let address = from.flatMap(Happening.Letter.address) else { return nil }
        return .init("mail", object: header, version: address)
    }

    static let messagesFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db")
    private static let lettersAtOnce = 400
    private static let messagesAtOnce = 30
    static let inboxes = "(m.mailbox IN (SELECT ROWID FROM mailboxes WHERE lower(url) LIKE '%/inbox') OR EXISTS (SELECT 1 FROM labels l "
        + "JOIN mailboxes b ON b.ROWID = l.mailbox_id WHERE l.message_id = m.ROWID AND lower(b.url) LIKE '%/inbox'))"

    static func mailIndex() -> URL? {
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mail")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: library.path),
              let version = names.compactMap({ $0.hasPrefix("V") ? Int($0.dropFirst()) : nil }).max() else { return nil }
        return library.appendingPathComponent("V\(version)/MailData/Envelope Index")
    }

    static func mailRows(_ sql: String, _ params: [JSONValue], limit: Int) throws -> [[JSONValue]] {
        guard let index = mailIndex() else { throw PersistenceCoreError.ioFailure("Mail has no index on this Mac.") }
        let reply = try PartFileReads.query(index, ["sql": .string(sql), "params": .array(params), "limit": .int(Int64(limit))])
        guard let rows = reply.objectValue?["rows"]?.arrayValue else { throw PersistenceCoreError.ioFailure("Mail's index gave no rows to read.") }
        return try rows.map { row in
            guard let cells = row.arrayValue else { throw PersistenceCoreError.ioFailure("Mail's index gave a row I cannot read.") }
            return cells
        }
    }

    private static func since(_ held: Held?, at now: Date, slack: TimeInterval) -> Date {
        min(held?.resting == true ? now : held?.readAt ?? now, now).addingTimeInterval(-slack)
    }

    static func line(_ text: String?) -> String {
        NativeAppSecretRedactor.redactText(text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @concurrent static func mail(held: Held?, at now: Date) async throws -> Reading {
        let day: TimeInterval = 86_400
        var rows: [[JSONValue]] = [], page: [[JSONValue]] = []
        let arrivals = since(held, at: now, slack: day)
        let recent = arrivals.timeIntervalSince1970
        let retention = 2 * day
        let pending = held?.marks.values.compactMap { mark -> TimeInterval? in
            guard mark.awaiting != nil, let end = mark.ends, end > now else { return nil }
            return end.timeIntervalSince1970 - retention
        }.min()
        let lower = min(recent, pending ?? recent)
        var after: [JSONValue] = [.double(lower), .int(0)]
        repeat {
            page = try mailRows("""
            SELECT m.ROWID, g.message_id_header, coalesce(m.subject_prefix, '') || coalesce(s.subject, ''), a.comment, a.address, m.date_received,
            substr(p.summary, 1, 1200), (SELECT group_concat(q.message_id_header, char(10)) FROM message_references r
            JOIN message_global_data q ON q.message_id = r.reference WHERE r.message = m.ROWID), b.url
            FROM messages m LEFT JOIN mailboxes b ON b.ROWID = m.mailbox LEFT JOIN subjects s ON s.ROWID = m.subject LEFT JOIN addresses a ON a.ROWID = m.sender
            LEFT JOIN message_global_data g ON g.ROWID = m.global_message_id LEFT JOIN summaries p ON p.ROWID = m.summary
            WHERE m.deleted = 0 AND (m.date_received, m.ROWID) > (?1, ?2) AND \(inboxes)
            ORDER BY m.date_received, m.ROWID LIMIT \(lettersAtOnce)
            """, after, limit: lettersAtOnce)
            rows += page
            if let last = page.last { after = [last[5], last[0]] }
        } while page.count == lettersAtOnce
        var items: [Item] = [], seen: Set<String> = []
        for row in rows where row.count == 9 {
            guard let received = row[5].finiteDoubleValue, let number = row[0].strictInt64, number > 0 else { continue }
            let header = row[1].stringValue.map(Happening.Letter.named)?.trimmedNonEmpty
            let account = row[8].stringValue.flatMap { URL(string: $0)?.host?.trimmedNonEmpty }
            let key = header ?? "row:" + String(number)
            let id = digest([account?.lowercased() ?? "", key])
            if let mark = held?.marks[id], held?.resting != true, let row = mark.awaiting?.row, let end = mark.ends, end > now {
                guard number == row else { continue }
            } else if received <= recent { continue }
            guard seen.insert(id).inserted else { continue }
            let earlier = digest([row[1].stringValue ?? key])
            let name = line(row[3].stringValue), address = line(row[4].stringValue), subject = line(row[2].stringValue), start = line(row[6].stringValue)
            let sender = name.isEmpty ? address : name
            let who = address.isEmpty || address == sender ? sender : sender + " <" + address + ">"
            let said = "Mail from " + (sender.isEmpty ? "an unnamed sender" : sender) + ": " + (subject.isEmpty ? "no subject" : subject)
            items.append(Item(id: id, digest: id, words: said, outside: true, names: [row[1].stringValue].compactMap(\.self),
                summary: start.trimmedNonEmpty, earlier: earlier, who: who.isEmpty ? nil : who,
                letter: Happening.Letter(id: header ?? id, from: address, who: sender,
                    answers: (row[7].stringValue ?? "").split(separator: "\n").map(String.init),
                    link: header?.addingPercentEncoding(withAllowedCharacters: .alphanumerics).map { "letter:message://%3C" + $0 + "%3E" },
                    mail: .init(row: number, header: header, account: account)),
                ends: Date(timeIntervalSince1970: received).addingTimeInterval(retention)))
        }
        return Reading(items: items, at: now, actsSince: arrivals)
    }

    @concurrent static func messages(held: Held?, at now: Date, dataRoot: URL) async throws -> Reading {
        let hour: TimeInterval = 3_600
        var asking: [String: JSONValue] = ["from_me": .bool(false), "limit": .int(Int64(messagesAtOnce)),
            "since": .string(LocalPIMConnectorActions.iso(since(held, at: now, slack: hour)))]
        var rows: [JSONValue] = []
        repeat {
            let answer = try await messagesAnswer(asking, dataRoot: dataRoot)
            guard let page = answer["messages"]?.arrayValue else { throw PersistenceCoreError.ioFailure("Messages gave no rows to read.") }
            rows += page
            asking["before_message_id"] = answer["older_before_message_id"]
        } while asking["before_message_id"] != nil
        var items: [Item] = []
        for row in rows.reversed().compactMap(\.objectValue) {
            guard row["associated_message_type"]?.integerValue ?? 0 == 0, row["item_type"]?.integerValue ?? 0 == 0,
                  let key = row["guid"]?.stringValue ?? row["message_id"]?.scalarText.map({ "row:" + $0 }),
                  let sent = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(row["date"]?.stringValue) else { continue }
            let id = digest([key])
            let handle = line(row["sender"]?.stringValue), named = line(row["sender_name"]?.stringValue)
            let sender = named.isEmpty ? handle : named, group = line(row["name"]?.stringValue)
            let text = line(row["text"]?.stringValue)
            let status = row["change_status"]?.stringValue
            let version = [status, row["date_edited"]?.stringValue, row["date_retracted"]?.stringValue]
            let changed = version.allSatisfy { $0 == nil } ? id : digest([key] + version.map { $0 ?? "" })
            let withdrawn = status == "retracted" || status == "edited_empty" || status == "change_unavailable"
                || (status == "parts_retracted" && text.isEmpty)
            let heading = switch status {
            case "retracted": "Withdrawn message"
            case "parts_retracted": "Partly withdrawn message"
            case "edited_empty": "Edited message (now empty)"
            case "edited": "Edited message"
            case "change_unavailable": "Changed message (unavailable)"
            default: "Message"
            }
            let said = heading + " from " + (sender.isEmpty ? "an unnamed sender" : sender) + (group.isEmpty ? "" : " in " + group)
                + (withdrawn ? "" : ": " + (!text.isEmpty ? text : row["has_attachments"] == .bool(true) ? "an attachment" : "its words do not read here"))
            items.append(Item(id: id, digest: changed, words: said, outside: true, names: ["guid", "thread_id"].compactMap { row[$0]?.stringValue },
                who: sender.isEmpty ? nil : handle.isEmpty || handle == sender ? sender : sender + " <" + handle + ">",
                letter: Happening.Letter(id: key, from: handle, who: sender,
                    answers: [row["thread_originator_guid"]?.stringValue].compactMap(\.self),
                    link: Happening.Letter.address(handle).map { "letter:sms:" + $0 }, withdrawn: withdrawn), ends: sent.addingTimeInterval(86_400)))
        }
        return Reading(items: items, at: now)
    }

    static func messagesAnswer(_ input: [String: JSONValue], dataRoot: URL) async throws -> [String: JSONValue] {
        try await NativeAgentEngine.forRoot(dataRoot).withPartDoor(envelope: .native("sense:messages")) { door in
            let result = try await door.perform("app", ["action": .string("messages.recent"), "args": .object(input)])
            guard let answer = ToolResult.stepAnswer(result).objectValue, answer["status"] == .string("completed") else {
                throw PartCallError(code: "messages_not_read", message: ChatToolOutcome.displaySummary(result: ToolResult(result).payload))
            }
            return answer
        }
    }
}
