import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AppToolExecutor+ChromeHandOver.swift` | `chrome.hand_over`: the tab goes to the user, one card asks them, and the errand waits on that card |

extension AppToolExecutor {
    func handOverChromeTab(input: [String: JSONValue], surface: String, turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        func refusal(_ words: String, _ path: String) -> ToolFailureError {
            ToolFailureError(words + " Nothing was handed over.", argumentPath: path, effects: .none, code: "bad_input", status: .refused,
                recovery: .correctArguments)
        }
        guard let text = input["url"]?.scalarText.trimmedNonEmpty, let address = URL(string: text), let host = address.host?.lowercased(),
              ["http", "https"].contains(address.scheme?.lowercased() ?? "") else {
            throw refusal("url is the http(s) address the errand needs.", "url")
        }
        guard let needs = input["needs"]?.scalarText.trimmedNonEmpty.map(ChromePageText.safe) else {
            throw refusal("needs says in a few words what the user has to do there.", "needs")
        }
        let root = securityCenter.dataRoot, store = DeskStore(dataRoot: root)
        let then = input["then"]?.scalarText.trimmedNonEmpty
        var held: DeskItem?
        if let name = input["handle"]?.scalarText.trimmedNonEmpty {
            held = try await store.liveState().matching(name, field: "handle").first
            guard held?.status.isTerminal == false else { throw refusal("handle names no open Desk item.", "handle") }
        }
        guard held != nil || then != nil else {
            throw refusal("Say what waits: handle, the Desk item this errand already is, or then, its next step in your own words.", "then")
        }
        let envelope = TurnEnvelope.current(turn: turn, surface: surface)
        let thread = envelope.senderIsNotOwner == true ? nil
            : AttentionOrigin(replyRoute: envelope.replyRoute, sessionId: turn.verifiedSessionID).flatMap(AttentionRouter.thread)
        let doors = try Door.asking(thread: thread, unless: nil, dataRoot: root, telegramDoor: interactions.telegramDoor)
            .filter { if case .conversation = $0 { false } else { true } }
        let key = ChromeWall.key(address)
        let wall = try await ChromeWall.standing(dataRoot: root).first { $0.id.hasPrefix(key) }?.id ?? key + UUID().uuidString.lowercased()

        var payload: [String: JSONValue] = ["wallId": .string(wall), "url": .string(address.absoluteString)]
        if let supplied = input["tab_id"], supplied != .null {
            guard let tab = Self.chromeTabID(supplied) else { throw refusal("tab_id is the tab number from chrome.status.", "tab_id") }
            payload["tabId"] = .int(tab)
        }
        let response = try await chrome().performInConversation(.handOver, payload: payload, verifiedSessionID: turn.verifiedSessionID,
            turn: turn.with(\.chromeOrigin, AppActionEnvironment.securityOrigin(turn: turn, surface: surface)),
            context: execution.macOperation(dataRoot: root))
        guard let handed = response.objectValue?["result"]?.objectValue, handed["wallId"] == .string(wall) else {
            let refused = response.objectValue?["result"] ?? response
            return refused.objectValue.map { JSONValue.object(BrowserAnswers.spelled($0)) } ?? refused
        }

        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let card = ChromeWall.card(wall, site: site, tab: ChromePageText.safe(handed["title"]?.stringValue ?? ""), needs: needs)
        let after = "The user was asked to \(needs) at \(site). Open \(address.absoluteString) in my own tab and go on from there; "
            + "if it still asks, say so in one line and do not hand it over again."
        let steer = PeerDataTaint.carried(turn: turn, surface: surface)
        var proposed = DeskStep(words: [then, after].compactMap { $0 }.joined(separator: " — "), when: MyQueue.When.ownTurn.stored,
            peers: steer.sources, elevated: steer.elevated, session: turn.verifiedSessionID, origin: turn.originPrincipal,
            replyRoute: envelope.persistedMetadata(), fileAccessCeiling: turn.fileAccessCeiling, turn: turn.id, run: turn.run)
        proposed.ownWork = turn.ownWork
        let step = proposed, waiting = held, steeredBy = turn.steeringStamp()
        let name = try await settle { () async throws -> String in
            func undone(_ words: String) -> ToolFailureError {
                ToolFailureError("The tab is the user's now, but this errand does not wait on it. " + words, effects: .partial, owner: "desk", recovery: .reconcile)
            }
            let filed: ForPerson.Filed
            do { filed = try await ForPerson.at(root).tell(card, doors: doors, steeredBy: steeredBy) }
            catch { throw undone("The card that asks them could not be written, so the Desk was left as it was: \(error.localizedDescription)") }
            do {
                guard let waiting else {
                    let item = try await MyQueue.add(step, blockedOn: ["exp:" + wall], store: store).entry.item
                    return "desk." + item.alias
                }
                _ = try await store.setBlockedOn(waiting.handle, blockers: waiting.blockedOn + ["exp:" + wall], waiting: true, note: after)
                return "desk." + waiting.alias
            } catch {
                let reason = "The Desk did not take the errand: " + error.localizedDescription
                guard filed == .born else { throw undone(reason + " The card stood before this and still does, for the other work on it.") }
                do { try await ForPerson.at(root).answered(wall, evidence: nil) }
                catch { throw undone(reason + " The card \(wall) could not be taken back and still asks them: " + error.localizedDescription) }
                throw undone(reason + " The card was taken back.")
            }
        }
        turn.execution?.noteFiledPromise()
        await ChromeWall.settlePassed(chrome(), dataRoot: root)

        var answer = TabHandedOver(waiting: name, detail: """
            The tab is the user's now and one card asks them. \(name) comes back by itself when the page opens in a tab left for it, when they \
            close the last of those, or when they dismiss the card. Other work held up by the same page: desk.wait {on:["\(wall)"]}.
            """, url: handed["url"]?.stringValue, cardId: wall)
        do {
            let knock = try await attention().tell(card, reach: .person(from: nil), turn: turn)
            answer.knock = knock.knockWords
            answer.destinations = knock.destinationFields.compactMapValues(\.stringValue)
        } catch {
            answer.knock = "failed"
            answer.knockError = error.localizedDescription
        }
        return try answer.answer(status: "ok", ["effects": .string("occurred")])
    }
}
