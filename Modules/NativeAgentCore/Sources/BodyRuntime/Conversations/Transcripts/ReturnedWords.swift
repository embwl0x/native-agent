import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ReturnedWords.swift` | The message that opened a return, saved by identity in its batch. For unbound deliveries read the step at reservation. Only the surviving message supplies words. |

public struct ReturnedWords: Codable, Sendable {
    let session: String
    let message: String

    struct Opening: Codable, Sendable {
        let stepTurn: String?
        let ask: ReturnedWords?
    }

    static func handle(_ route: String, _ members: [Happening]) -> String? {
        if let work = WorkConversation.handle(route) { return work }
        let handles = Set(members.compactMap { member -> String? in
            guard member.kind == .moment, member.subject.hasPrefix("queue:") else { return nil }
            return String(member.subject.dropFirst("queue:".count))
        })
        return handles.count == 1 ? handles.first : nil
    }

    static func opening(on route: String, members: [Experience], root: URL) async throws -> Opening {
        let news = members.compactMap(\.happening)
        if let handle = handle(route, news) {
            let item = try await DeskStore(dataRoot: root).liveState().items.first { $0.handle == handle }
            if !MindStream.independentlyRequested(members, in: item) {
                return Opening(stepTurn: item?.step?.turn, ask: await ask(for: item?.step, before: Date(), root: root))
            }
        }
        return Opening(stepTurn: nil, ask: await ask(on: route, news: news, before: Date(), root: root))
    }

    fileprivate static func ask(for step: DeskStep?, before at: Date, root: URL) async -> Self? {
        guard let step, let turn = step.turn,
              let session = step.source == nil ? step.session : step.heardIn?.session else { return nil }
        return await asked(in: session, turn: turn, before: at, root: root)
    }

    fileprivate static func ask(on route: String, news: [Happening], before at: Date, root: URL) async -> Self? {
        let returns = news.filter { $0.kind == .returned && !AgentConversationStore.isDeliveryReceipt($0) }
        guard returns.count == 1, let member = returns.first, let cause = member.cause else { return nil }
        let turn: String
        if member.subject.hasPrefix("job:") {
            turn = cause
        } else if member.subject.hasPrefix("conversation:") {
            do {
                let records = try AgentConversationStore(dataRoot: root).records(reconcilingApprovals: false)
                let sends = records.filter { "conversation:" + $0.id == member.subject }
                    .flatMap { $0.exchanges ?? [] }.filter { $0.id == cause }
                guard sends.count == 1, let send = sends.first, send.sentAt <= at, let sent = send.turn else { return nil }
                turn = sent
            } catch {
                nativeLog("Return: unable to read the send: %@", error.localizedDescription)
                return nil
            }
        } else { return nil }
        return await asked(in: route, turn: turn, before: at, root: root)
    }

    private static func asked(in session: String, turn: String, before at: Date, root: URL) async -> Self? {
        do {
            guard !turn.isEmpty, NativeAgentChatSessionID.normalizedPathComponent(session) == session,
                  let heard = try await ExperienceStore.at(root).experience(turn), heard.kind == .heard,
                  heard.attribution?.speaker == .owner, let when = DeskClock.parseISO(heard.at), when <= at else { return nil }
            let source = TurnRunner.transcriptRef(session, "").source
            let messages = heard.evidence.filter { $0.source == source }
            guard messages.count == 1, let message = messages.first?.id, !message.isEmpty else { return nil }
            let rows = try await StandingTranscripts.saved(at: SessionHistoryReader.liveTranscript(session, in: root)).rows
            guard !rows.contains(where: {
                $0.savedMessageID != message && ExchangeLineage.Receipt($0.facts)?.turn == turn
            }) else { return nil }
            return Self(session: session, message: message)
        } catch {
            nativeLog("Return: unable to read the asking turn: %@", error.localizedDescription)
            return nil
        }
    }
}

extension NativeAgentEngine {
    @concurrent public nonisolated func asksAnswered(by deliveries: Set<String>) async -> [String: ReturnedWords?] {
        var answers: [String: ReturnedWords?] = [:]
        var earlier: [String: (handle: String, at: Date)] = [:]
        for id in deliveries where id.hasPrefix("return:") {
            do {
                guard let (batch, at) = try await ExperienceStore.at(dataRoot).delivered(id) else { continue }
                if let context = batch.context {
                    answers[id] = .some(try JSONDecoder().decode(ReturnedWords.Opening.self, from: context).ask)
                    continue
                }
                let members = try await Attention.members(of: batch, dataRoot: dataRoot)
                let news = members.compactMap(\.happening)
                if let handle = ReturnedWords.handle(batch.route, news) {
                    let item = try await DeskStore(dataRoot: dataRoot).liveState().items.first { $0.handle == handle }
                    if !MindStream.independentlyRequested(members, in: item) {
                        earlier[id] = (handle, at)
                        continue
                    }
                }
                answers[id] = .some(await ReturnedWords.ask(on: batch.route, news: news, before: at, root: dataRoot))
            } catch { continue }
        }
        do {
            let steps = try await DeskStore(dataRoot: dataRoot).steps(at: earlier)
            for (id, delivery) in earlier {
                answers[id] = .some(await ReturnedWords.ask(for: steps[id], before: delivery.at, root: dataRoot))
            }
        } catch { nativeLog("Return: unable to read the step at delivery: %@", error.localizedDescription) }
        return answers
    }

    @concurrent public nonisolated func wordsAnswered(_ asks: [String: ReturnedWords]) async -> [String: InHand] {
        var answers: [String: InHand] = [:]
        for (session, entries) in Dictionary(grouping: asks, by: { $0.value.session }) {
            let ids = Set(entries.map { $0.value.message })
            guard NativeAgentChatSessionID.normalizedPathComponent(session) == session,
                  let read = try? await transcripts.checkedTranscript(session, cached: true) else { continue }
            let found = read.messages.filter { ids.contains($0.savedMessageID ?? "") }
            let rows = Dictionary(grouping: found, by: { $0.savedMessageID ?? "" })
            for (id, ask) in entries {
                guard let matches = rows[ask.message], matches.count == 1, let row = matches.first,
                      row.role == "user", row.row.savedSession == session, let words = row.content.trimmedNonEmpty else { continue }
                answers[id] = InHand(.words, line: InHand.line(words), message: ask.message, session: session)
            }
        }
        return answers
    }
}
