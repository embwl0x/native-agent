import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `Faults+Turns.swift` | What approvals, queue steps, scheduled reads, helpers, granted senses, Telegram and quiet hours say is wrong with them now; the clock's and the Desk's own files are Doctor's to name |

extension Faults {
    static func turns(_ root: URL) async -> [Fault] {
        await approvals(root) + scheduled(root) + helpers(root) + senses() + telegram(root) + quietHours(root)
    }

    private static func approvals(_ root: URL) async -> [Fault] {
        let inbox = ApprovalInbox(root: root), records: [ApprovalRecord]
        do { records = try inbox.recordsUnlocked().filter { $0.state.isTerminal } }
        catch {
            return [unread("approvals", "Approvals", error, file: inbox.approvalsPath,
                           shape: "Repair only the malformed approval's fields; never decide, drop or reorder one.", page: "page:inbox")]
        }
        var faults = records.compactMap { saved -> Fault? in
            let record = inbox.withUnsavedResult(saved)
            let words: String, tap: String
            if let unfinished = record.unfinished, record.approvalDecision == .approved { (words, tap) = (unfinished, "Quit NativeAgent and open it again") }
            else if record.resultUnsaved { (words, tap) = ("It ran, and its result is not saved yet.", "Inbox → Earlier, before closing the app") }
            else { return nil }
            return Fault(id: "approval:" + record.id, title: record.title, words: NativeAppSecretRedactor.redactText(words),
                since: record.resolvedAt.flatMap(NativeTimestampFormat.parseISO8601),
                remedy: Repair.remedy(owner: "Approval " + record.id, nextCall: nil, tap: tap), page: "page:inbox", steeredBy: steering(record))
        }
        let unknown = Dictionary(records.lazy.filter { ApprovalInbox.continuationOutcomeIsUnknown($0) }
            .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard !unknown.isEmpty, let state = try? await DeskStore(dataRoot: root).liveState() else { return faults }
        for entry in state.items.lazy.compactMap(MyQueue.entry) {
            guard case .afterCard(let card)? = MyQueue.when(entry), let record = unknown[card] else { continue }
            faults.append(Fault(id: "queue.card:" + entry.item.handle, title: entry.name,
                words: "It waited on “\(record.title)”. The turn that took it up after the answer did not finish, so whether it was done is unknown.",
                since: record.resolvedAt.flatMap(NativeTimestampFormat.parseISO8601),
                remedy: Repair.remedy(owner: entry.name, nextCall: call(["page": .string("desk")]), tap: nil, instruction: """
                    Read what that turn did in the conversation the card came from, then use desk.close if the step was done, or queue.update to give \
                    it a new time. Never repeat an effect to find out.
                    """), page: "page:desk", steeredBy: steering(record)))
        }
        return faults
    }

    private static func steering(_ record: ApprovalRecord) -> [String] {
        PeerDataTaint.steerOrUnrecorded(in: record.payload.objectValue?["peer"]).sources
    }

    private static func scheduled(_ root: URL) -> [Fault] {
        let times = (try? OneClock.readSavedTimes(at: OneClock.savedTimesURL(dataRoot: root))) ?? [:]
        return times.values.compactMap { time in
            guard time.isPending else { return nil }
            let stopped = time.stoppedRecurring()
            guard let words = stopped.map({ "It has no next time: " + $0.localizedDescription }) ?? time.failure?.words else { return nil }
            let name = time.payload?.objectValue?["name"]?.stringValue ?? time.id
            let place = [BotRunnerScheduler.clockOwner: "bots", "part": "tools"][time.owner]
            return Fault(id: "clock:" + time.id, title: name, words: NativeAppSecretRedactor.redactText(words),
                since: stopped == nil ? time.failure?.at : time.next,
                remedy: Repair.remedy(owner: "Scheduled time " + time.id,
                    nextCall: call([place == nil ? "action" : "page": .string(place ?? "schedule.list")]), tap: nil,
                    instruction: "Correct what it reads or when it runs, or cancel it and schedule it again; its next good read clears this."),
                page: "page:" + (place ?? "desk"))
        }
    }

    private static func helpers(_ root: URL) -> [Fault] {
        let disk = StandingBotsDisk(dataRoot: root), store = BotDefinitionStore(dataRoot: root), page = "page:bots"
        func read(_ path: URL, _ title: String, _ body: () throws -> Void) -> Fault? {
            do { try body(); return nil } catch {
                return unread("helper:" + path.lastPathComponent, title, error, file: path,
                              shape: "Keep every helper, run and missed run it still holds.", page: page)
            }
        }
        let definitions = disk.root.appendingPathComponent("definitions")
        let queue = disk.root.appendingPathComponent("run-queue.json"), missed = disk.root.appendingPathComponent("missed-runs.json")
        var files: [URL] = []
        var faults = [
            read(definitions, "Helpers") { files = try store.definitionFiles() },
            read(queue, "Helpers' waiting runs") { _ = try disk.read([UUID: BotRunQueue.QueuedRequest].self, at: queue) },
            read(missed, "Helpers' missed runs") { _ = try disk.read([String: BotMissedRun].self, at: missed) },
        ].compactMap { $0 }
        faults += files.compactMap { file in
            read(file, "A helper") {
                guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else {
                    throw StandingBotsError.corruptStore("invalid definition filename")
                }
                _ = try disk.definition(id)
            }
        }
        do { _ = try BotRunLimits.checkedMinimumInterval() } catch {
            faults.append(Fault(id: "helper.interval", title: "Closest a helper may run", words: Self.words(error), since: nil,
                remedy: Repair.remedy(owner: "Helpers settings", nextCall: nil, tap: "Helpers settings → Closest a bot may run"), page: page))
        }
        return faults
    }

    private static func senses() async -> [Fault] {
        await GrantedSenses.shared.failing.map { key, failure in
            Fault(id: "sense.granted:" + key, title: failure.sense.name, words: NativeAppSecretRedactor.redactText(
                    "What changed in it could not be read: \(failure.words) What was last held is kept, and the next change is read against it."),
                since: failure.since, remedy: Repair.remedy(owner: failure.sense.source.name, nextCall: nil,
                    tap: "Trust → Apps and features → " + failure.sense.source.name), page: "page:trust", steeredBy: [])
        }
    }

    private static func telegram(_ root: URL) async -> [Fault] {
        let page = "page:connectors/telegram"
        var faults: [Fault] = []
        do {
            for inbox in try TelegramUpdateInbox.inboxes(dataRoot: root) {
                guard let damage = try await inbox.damage() else { continue }
                faults.append(Fault(id: "telegram.inbox:" + (damage.owner ?? ""), title: "Telegram messages", words: damage.message, since: nil,
                                    remedy: damage.remedy(), page: page))
            }
        } catch {
            faults.append(unread("telegram.inbox", "Telegram messages", error, file: root.appendingPathComponent("telegram"),
                                 shape: "Make the folder readable again; change no message in it.", page: page))
        }
        do {
            for (key, issue) in try TelegramApprovalFiler.deliveryIssues(dataRoot: root) {
                faults.append(Fault(id: "telegram.edit:" + key, title: "Telegram card", words: "I couldn't update the message. " + issue,
                    since: nil, remedy: Repair.remedy(owner: "Telegram", nextCall: nil, tap: "Connectors → Telegram"), page: page))
            }
        } catch {
            faults.append(unread("telegram.approvals", "Approval cards on Telegram", error,
                                 file: root.appendingPathComponent("workflows/approvals/telegram-deliveries.json"),
                                 shape: "Keep every delivery whose Telegram receipt it still holds.", page: page))
        }
        return faults
    }

    private static func quietHours(_ root: URL) -> [Fault] {
        do { _ = try TurnQuietHoursWindow.checkedRead(dataRoot: root); return [] } catch {
            return [unread("quiet_hours", "Quiet hours", error, file: root.appendingPathComponent("user_prefs.json"),
                           shape: "Keep every other preference it holds.")]
        }
    }

    private static func call(_ input: [String: JSONValue]) -> JSONValue {
        .object(["tool": .string("app"), "input": .object(input)])
    }

    private static func words(_ error: any Error) -> String {
        let said = switch error {
        case StandingBotsError.invalidValue(let words), StandingBotsError.corruptStore(let words): words
        default: error.localizedDescription
        }
        return NativeAppSecretRedactor.redactText(said)
    }

    private static func unread(_ id: String, _ title: String, _ error: any Error, file: URL, shape: String, page: String? = nil) -> Fault {
        let own = (error as? ToolFailureError)?.remedy(defaultOwner: file.path) ?? .null
        let remedy = own == .null ? Repair.remedy(owner: file.path,
            nextCall: call(["action": .string("files.read"), "args": .object(["path": .string(file.path)])]), tap: nil,
            instruction: ToolFailureError.fileRepairInstruction(file, shape: shape)) : own
        return Fault(id: id, title: title, words: words(error), since: nil, remedy: remedy, page: page)
    }
}
