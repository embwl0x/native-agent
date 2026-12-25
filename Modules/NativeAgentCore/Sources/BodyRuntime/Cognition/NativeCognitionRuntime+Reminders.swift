import Foundation
import NativeAgentShared
import MacNerves
import MindCore
import SenseCore
import NativeAgentCore
import DeskCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `NativeCognitionRuntime+Reminders.swift` | File requested fixed words at their occurrence and take the conversation's ordered copies through its own admission |

extension NativeCognitionRuntime {
    func fileDueReminders(_ index: MyQueueReady.Index, at date: Date, revision: UInt64) async {
        let reminders = index.items.values.filter(MyQueueReady.isReminder)
        guard !reminders.isEmpty else { return }
        let context = MyQueue.Context(now: date, completedCards: [], occurrence: { IntentionClock.occurrence($0, at: $1) })
        let due = MyQueueReady.due(items: reminders, index: index, context: context, owed: []).moments
        guard !due.isEmpty else { return }
        let times: [String: OneClock.Time]
        do { times = try await OneClock.at(dataRoot).queueTimes() }
        catch { queueFailed("reminder", MyQueueReady.owner, error.localizedDescription); return }
        for moment in due.sorted(by: { $0.occurrence < $1.occurrence }) {
            guard let entry = MyQueue.entry(moment.item), let words = MyQueue.spoken(entry),
                  !MyQueueReady.accepted(moment, in: times) else { continue }
            let once = MyQueueReady.once(entry.item, moment.occurrence)
            let delivery = MyQueueReady.delivery(entry, words: words, occurrence: once)
            let key = TurnRunner.proactiveSpeechIdempotencyKey(scope: "intention.say:" + entry.item.handle, content: delivery)
            do {
                if delivery != once, MyQueue.spokeUnderOccurrence(entry, words: words) { continue }
                if try await MyQueueCarried.run(once: delivery, dataRoot: dataRoot)?.done == true { continue }
                if try await ForPerson.at(dataRoot).matter(key) != nil { continue }
                let admission = MomentAdmission(moment: moment, revision: revision, index: index, owed: [], reminderContext: context)
                guard await admits(admission), revision == DeskStore.currentRevision else { continue }
                let session = ConversationAnchor.currentSessionId(dataRoot: dataRoot) ?? entry.step.session
                let dueAt = moment.occurrence.formatted(date: .abbreviated, time: .shortened)
                let note = Matter(id: key, form: .words, from: AttentionRouter.timed, title: PersonaCompiler.agentDisplayName(dataRoot: dataRoot),
                    subtitle: "Your reminder, due " + dueAt, summary: words, open: session.map { "chat:" + $0 },
                    evidence: [.init(source: "queue-occurrence", id: once)], requested: true)
                try await ForPerson.at(dataRoot).tell(note, doors: Door.person(thread: .conversation(session ?? "")),
                    steeredBy: entry.step.peers + entry.step.elevated, decided: .requested)
            } catch { queueFailed("reminder", key, error.localizedDescription) }
        }
    }

    nonisolated static func owesReminder(_ matter: Experience) -> Bool {
        matter.isReminder && matter.owes[Door.conversation("").key]?.phase.isSettled == false
    }

    func deliverReminderCopies() async {
        do {
            let open = try await ExperienceStore.at(dataRoot).open(addressedTo: ForPerson.person)
            var blocked = Set(ChatTurnSteering.liveSessions(dataRoot: dataRoot))
            for matter in open.filter(Self.owesReminder).sorted(by: Self.reminderOrder) {
                guard !isAdmissionClosed, !Task.isCancelled else { return }
                guard let owed = matter.owes[Door.conversation("").key], case .conversation(let saved)? = Door(address: owed.to),
                      let words = matter.face?.words else { continue }
                let destination = saved.isEmpty ? ConversationAnchor.currentSessionId(dataRoot: dataRoot) : saved
                guard let session = destination, !blocked.contains(session) else { continue }
                let door = Door.conversation(session)
                do {
                    let engine = try rootEngine()
                    let chat = engine.chatClient(tools: engine.toolDispatchClient(enforceAppAutonomy: false))
                    let route = try await HumanConversationReader.read(sessionID: session, dataRoot: dataRoot).route
                    var turn = Turn(dataRoot: dataRoot, session: session).with(\.envelope, route)
                    turn.peerSteering = PeerDataTaint(dataRoot: dataRoot, restoring: matter.steeredBy ?? ["unrecorded"])
                    let root = dataRoot
                    try await TurnAdmission.admittedAlone(turn: turn, dataRoot: root, sessionID: session) { held in
                        let owner = ForPerson.at(root)
                        guard let current = try await owner.matter(matter.id), Self.owesReminder(current) else { return }
                        if current.owes[door.key]?.phase == .dispatchStarted {
                            guard current.owes[door.key]?.to == door.address else { return }
                            if let message = try await TurnRunner.reminderCopy(matter.id, in: session, dataRoot: root) {
                                try await owner.accepted(matter.id, door, evidence: .init(source: Matter.messages(session), id: message))
                                return
                            }
                        } else {
                            guard let attempt = try await owner.reserve(matter.id, door, retrying: true),
                                  try await owner.started(attempt) else { return }
                        }
                        let outcome = try await chat.speakProactively(content: words, caller: .reachOut, idempotencyKey: matter.id,
                            sessionId: session, turn: held)
                        switch outcome {
                        case .posted(let actual, _, let message), .duplicate(let actual, _, let message):
                            try await settle {
                                try await owner.accepted(matter.id, door, evidence: .init(source: Matter.messages(actual), id: message))
                            }
                        }
                    }
                } catch {
                    blocked.insert(session)
                    queueFailed("copy", matter.id, error.localizedDescription)
                }
            }
        } catch { queueFailed("copies", MyQueueReady.owner, error.localizedDescription) }
    }

    private nonisolated static func reminderOrder(_ a: Experience, _ b: Experience) -> Bool {
        func due(_ row: Experience) -> Date {
            row.evidence.first { $0.source == "queue-occurrence" }.flatMap { MyQueueCarried.occurrenceDate($0.id) } ?? .distantPast
        }
        return (due(a), a.at, a.id) < (due(b), b.at, b.id)
    }
}
