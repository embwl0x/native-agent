import Foundation
import ProviderRouting
import MindCore
import DeskCore
import SenseCore
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `AgentScreen+RecentLife.swift` | Read recent thoughts, resolve recorded act effects to their causes and show owed events |

extension AgentScreen {
    static func elsewhereRoom(workspace: WorkspaceOperation, dataRoot: URL, scope: String, now: Date = Date()) async -> String {
        guard let reading = await readElsewhere(dataRoot: dataRoot, scope: scope, turn: now, since: nil) else {
            return screen(["ELSEWHERE", "closed"], [["Remember across conversations is off."]], verbs: [])
        }
        if let failure = reading.failure { return failure }
        let peer = workspace.turn?.untrustedSteering == true
        let lines = lifeLines(reading, scope: scope, peer: peer, now: now, wordCap: 2_000, totalCap: 12_000)
        return screen(["ELSEWHERE", "newest first"], [lines], verbs: [])
    }

    fileprivate struct ElsewhereAct: Sendable {
        let id: String
        let door: String
        let personDoor: Bool
        let target: String?
        let outcome: Experience.Outcome
        let at: Date
        let cause: [String]
    }

    package struct ElsewhereReading: Sendable {
        fileprivate var failure: String? = nil
        fileprivate var rowFailures: [String] = []
        fileprivate var rows: [Experience] = []
        fileprivate var acts: [ElsewhereAct] = []
        fileprivate var actFailures: [String] = []
        fileprivate var peerNames: [String: String] = [:]
        fileprivate var desk: DeskState?
        package fileprivate(set) var since: Date?
        package var lineage: Set<String> = []
        package var lastThought: (id: String, answer: String, at: Date, words: String)?
        package var failed: Bool { failure != nil || !rowFailures.isEmpty || !actFailures.isEmpty }
    }

    package static func readElsewhere(dataRoot: URL, scope: String?, members: [String] = [], lineage: Set<String> = [], turn: Date,
                                      since: Date?) async -> ElsewhereReading? {
        do {
            guard try MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot) else { return nil }
            let read = try await ExperienceStore.at(dataRoot).conversationLife(in: (scope.map { [$0] } ?? []) + members,
                                                                              since: since, through: turn, includeActs: scope != nil)
            let rows = read.rows.experiences
            let indexed = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            let lastThought = rows.first { row in
                row.kind == .thought && row.outcome?.thought?.isEvidence == true && row.steeredBy == []
            }.flatMap { row -> (id: String, answer: String, at: Date, words: String)? in
                guard let at = NativeTimestampFormat.parseISO8601FractionalFirst(row.at),
                      let run = row.thought?.run, let answer = indexed[Experience.answer(run: run)], answer.steeredBy == [],
                      let words = answer.face?.words, !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return (row.id, answer.id, at, words)
            }
            let acts: (lines: [ElsewhereAct], failures: [String])
            if let scope {
                do {
                    acts = try await elsewhereActs(read.acts, dataRoot: dataRoot, scope: scope, since: read.since, now: turn, indexed: indexed,
                        sessions: SessionConversation(dataRoot: dataRoot))
                } catch {
                    return ElsewhereReading(failure: nameFailure(error), since: read.since, lastThought: lastThought)
                }
            } else { acts = ([], []) }
            var reading = ElsewhereReading(rowFailures: read.rows.unreadable.map(\.words), rows: rows,
                acts: acts.lines, actFailures: acts.failures, since: read.since, lineage: lineage, lastThought: lastThought)
            if scope != nil, !rows.isEmpty || !acts.lines.isEmpty {
                reading.desk = try? await DeskStore(dataRoot: dataRoot).liveState()
                do { reading.peerNames = try AgentContactIdentity(dataRoot: dataRoot).peerNames }
                catch { reading.actFailures.append(nameFailure(error)) }
            }
            return reading
        } catch { return ElsewhereReading(failure: nameFailure(error)) }
    }

    private static func elsewhereActs(_ read: ExperienceStore.Folded, dataRoot: URL, scope: String, since: Date, now: Date,
                                      indexed: [String: Experience], sessions: SessionConversation) async throws
        -> (lines: [ElsewhereAct], failures: [String]) {
        let path = dataRoot.appendingPathComponent("experiences/experiences.sqlite").path
        func unavailable(_ detail: String) -> ToolFailureError {
            ToolFailureError("Actions elsewhere could not be read: " + detail, effects: .none, owner: path,
                instruction: "Repair the reported experience or its transcript evidence before advancing this reading.", recovery: .repair)
        }
        do {
            let store = ExperienceStore.at(dataRoot)
            let born = read.experiences
            let effected = Set(born.filter { $0.outcome?.effects == .occurred }.map(\.id))
            var dispatchUnreadable = 0
            var mindActs: Set<String> = []
            var targets: [String: String] = [:]
            var invocations: [String: String] = [:]
            if !effected.isEmpty {
                var query = ExperienceStore.DetailQuery(from: since, through: now)
                query.closingDispatchIDs = effected
                let dispatches = try await TurnTracePersistLane(dataRootOverride: dataRoot).events(query)
                dispatchUnreadable = dispatches.unreadable
                for event in dispatches.events {
                    guard let payload = event.payload.objectValue, let id = payload["receipt"]?.objectValue?["id"]?.stringValue else { continue }
                    invocations[id] = payload["invocationID"]?.stringValue
                    if event.sessionId == Attention.stream { mindActs.insert(id) }
                    if let link = payload["face"]?.stringValue, case .page(let page, let item)? = FaceLink(link) {
                        targets[id] = item ?? page
                    } else if let host = payload["target"]?.stringValue { targets[id] = host }
                }
            }
            var causes = Dictionary(uniqueKeysWithValues: born.map { ($0.id, $0) })
            func heardTranscript(_ row: Experience) -> Experience.Ref? {
                guard row.kind == .heard else { return nil }
                return row.evidence.first { $0.source.hasPrefix("chat/messages/") && $0.source.hasSuffix(".jsonl") }
            }
            var candidates: [(act: Experience, reference: String, session: String, outcome: Experience.Outcome, at: Date)] = []
            var native: [ElsewhereAct] = []
            var failures: [String] = []
            func gap(_ error: Error) {
                let named: String
                if let typed = error as? ToolFailureError { named = nameFailure(typed) }
                else { named = nameFailure(unavailable(error.localizedDescription)) }
                if !failures.contains(named) { failures.append(named) }
            }
            if dispatchUnreadable > 0 { gap(unavailable("\(dispatchUnreadable) closing dispatch rows are unreadable.")) }
            for record in read.unreadable { gap(unavailable(record.words)) }
            let outerReceipts = Set(born.compactMap { act -> String? in
                guard let invocation = invocations[act.id], let parent = act.cause.first, invocations[parent] == invocation else { return nil }
                return parent
            })
            for act in born {
                guard !outerReceipts.contains(act.id), let outcome = act.outcome, outcome.effects == .occurred else { continue }
                do {
                    guard let at = NativeTimestampFormat.parseISO8601FractionalFirst(act.at) else {
                        throw unavailable("Experience " + act.id + " has an unreadable birth time.")
                    }
                    guard at <= now else { continue }
                    if !disclosesRecentLifeWords(act) { targets[act.id] = nil }
                    if mindActs.contains(act.id) {
                        if scope != Attention.stream {
                            native.append(ElsewhereAct(id: act.id, door: ownDoor, personDoor: false, target: targets[act.id], outcome: outcome, at: at, cause: act.cause))
                        }
                        continue
                    }
                    var cause = act, visited: Set<String> = [act.id]
                    var transcript: Experience.Ref?
                    while transcript == nil {
                        transcript = heardTranscript(cause)
                        if transcript != nil { break }
                        guard let first = cause.cause.first else { break }
                        guard visited.insert(first).inserted else { throw unavailable("Experience " + act.id + " has a circular cause.") }
                        var next: Experience?
                        for id in cause.cause where next == nil {
                            if let kept = causes[id] { next = kept }
                            else if let heard = indexed[id], let reference = heardTranscript(heard) {
                                next = heard
                                transcript = reference
                            } else if let read = try await store.experience(id) {
                                causes[id] = read
                                next = read
                            }
                        }
                        guard let next else { break }
                        visited.insert(next.id)
                        cause = next
                    }
                    guard let transcript else { continue }
                    let session = String(transcript.source.dropFirst("chat/messages/".count).dropLast(".jsonl".count))
                    guard NativeAgentChatSessionID.normalizedPathComponent(session) == session, !transcript.id.isEmpty else {
                        throw unavailable("Experience " + cause.id + " has unreadable transcript evidence.")
                    }
                    guard session != scope, !sessions.isHelper(session) else { continue }
                    guard sessions.kind(session) != nil else {
                        throw unavailable("Conversation classification is unavailable for " + session + ".")
                    }
                    candidates.append((act, "message:" + session + "/" + transcript.id, session, outcome, at))
                } catch { gap(error) }
            }
            guard !candidates.isEmpty else { return (native, failures) }
            let resolver = ConversationHistory.ExperienceResolver(dataRoot: dataRoot)
            var source: [String: (session: String, row: [String: JSONValue])] = [:]
            let unindexed = Dictionary(grouping: candidates, by: \.session)
            for (_, group) in unindexed.sorted(by: { $0.key < $1.key }) {
                do {
                    let references = group.map(\.reference)
                    let resolved = try await resolver.resolve(for: references, includingSourceRows: true).messages
                    source.merge(resolved) { _, new in new }
                } catch { gap(error) }
            }
            let lines = candidates.compactMap { candidate -> ElsewhereAct? in
                do {
                    guard let origin = source[candidate.reference], let kind = sessions.kind(candidate.session) else {
                        throw unavailable("The originating transcript row is unavailable for " + candidate.reference + ".")
                    }
                    let speech = ContactThread.Line(origin.row)
                    if let failure = speech.provenanceFailure { throw unavailable(failure) }
                    guard case .string? = origin.row["content"], speech.date != nil else {
                        throw unavailable("The originating transcript row has unreadable content or time for " + candidate.reference + ".")
                    }
                    guard let door = spokenDoor(speech, kind: kind) else { return nil }
                    return ElsewhereAct(id: candidate.act.id, door: door, personDoor: door != "bridge" && door != ownDoor,
                        target: targets[candidate.act.id], outcome: candidate.outcome, at: candidate.at, cause: candidate.act.cause)
                } catch { gap(error); return nil }
            }
            return ((native + lines).sorted { ($0.at, $0.id) < ($1.at, $1.id) }, failures)
        } catch let failure as ToolFailureError { throw failure }
        catch { throw unavailable(error.localizedDescription) }
    }

    private static let actLines = 8
    private static let turnWordCap = 280
    private static let turnTotalCap = 4_000

    static func disclosesRecentLifeWords(_ row: Experience) -> Bool {
        if row.kind != .act, let happening = row.happening { return (happening.peers ?? []).isEmpty && (happening.elevated ?? []).isEmpty }
        return row.steeredBy == []
    }

    fileprivate static func disclosedActs(_ reading: ElsewhereReading, peer: Bool, shown: Set<String>) -> [ElsewhereAct] {
        reading.acts.filter { (!peer || $0.personDoor) && !shown.contains($0.id) && !$0.cause.contains(where: reading.lineage.contains) }
    }

    package static func breath(dataRoot: URL, scope: String, peer: Bool, since: Date?, shown: Set<String>, lineage: Set<String>,
                               now: Date) async -> (text: String?, read: Bool, acts: [String]) {
        guard let reading = await readElsewhere(dataRoot: dataRoot, scope: scope, lineage: lineage, turn: now, since: since)
        else { return (nil, false, []) }
        if let failure = reading.failure { return (failure, false, []) }
        let lines = lifeLines(reading, scope: scope, peer: peer, shown: shown, now: now,
                              wordCap: turnWordCap, totalCap: turnTotalCap)
        let acts = disclosedActs(reading, peer: peer, shown: shown).suffix(actLines).map(\.id)
        return (lines.isEmpty ? nil : "Elsewhere since your last step:\n" + lines.joined(separator: "\n"), !reading.failed, acts)
    }

    package static func elsewhere(dataRoot: URL, scope: String, surface: String, peer: Bool, turn: Date?,
                                  reading: ElsewhereReading? = nil, shown: Set<String> = []) async -> (text: String?, through: Date?)? {
        guard door(surface) != nil || scope == Attention.stream else { return nil }
        let now = turn ?? Date()
        let gathered: ElsewhereReading?
        if let reading { gathered = reading }
        else { gathered = await readElsewhere(dataRoot: dataRoot, scope: scope, turn: now, since: nil) }
        guard let reading = gathered else { return (nil, nil) }
        if let failure = reading.failure { return (failure, reading.since) }
        let lines = lifeLines(reading, scope: scope, peer: peer, shown: shown, now: now,
                              wordCap: turnWordCap, totalCap: turnTotalCap)
        return (lines.isEmpty ? nil : lines.joined(separator: "\n"), reading.failed ? reading.since : now)
    }

    private static func lifeLines(_ reading: ElsewhereReading, scope: String, peer: Bool, shown: Set<String> = [],
                                  now: Date, wordCap: Int, totalCap: Int) -> [String] {
        guard let since = reading.since else { return [] }
        let indexed = Dictionary(uniqueKeysWithValues: reading.rows.map { ($0.id, $0) })
        let thoughts = Set(reading.rows.compactMap { $0.thought?.run }.map { Experience.answer(run: $0) })
        let answered = Set(reading.rows.filter { $0.kind == .answer && !thoughts.contains($0.id) }.flatMap(\.cause))
        func session(_ row: Experience) -> String? {
            let destinations = row.addressedTo + row.owes.sorted { $0.key < $1.key }.map { $0.value.to }
            if let to = destinations.first(where: { $0.hasPrefix("conversation:") }) { return String(to.dropFirst(13)) }
            if let ref = row.evidence.first(where: { $0.source.hasPrefix("chat/messages/") && $0.source.count > 14 }) {
                let file = ref.source.dropFirst(14)
                return String(file.hasSuffix(".jsonl") ? file.dropLast(6) : file)
            }
            return nil
        }
        var clippedWords = false
        func words(_ row: Experience) -> String {
            guard !peer, disclosesRecentLifeWords(row) else { return "" }
            let text = ToolCallParser.stripProtocolDebris(ChatSecretRedactor.redactText(row.face?.words ?? row.happening?.words ?? ""))
            return clip(text, wordCap) { clippedWords = true }
        }
        func agentHandle(_ address: String) -> String {
            address.hasPrefix("agent:") ? String(address.dropFirst(6)) : address
        }
        func name(_ address: String, disclose: Bool = true) -> String {
            if address == "conversation:" + Attention.stream { return "my own mind" }
            if address.hasPrefix("queue:desk_") {
                guard disclose, let item = reading.desk?.items.first(where: { "queue:" + $0.handle == address }) else { return "a Desk item" }
                return "desk." + item.alias
            }
            let handle = agentHandle(address)
            guard handle.hasPrefix("peer:") else { return Experience.addressSpellings(address).current }
            guard disclose else { return "an agent" }
            return reading.peerNames[handle].map { clip(ChatSecretRedactor.redactText($0), 100) } ?? "an agent"
        }
        func isAgent(_ address: String) -> Bool {
            address.hasPrefix("agent:") || address.hasPrefix("peer:")
        }
        func party(_ address: String?, disclose: Bool, unknown: String) -> String {
            guard let address else { return unknown }
            switch address {
            case "person": return "the user"
            case "self": return "myself"
            default:
                guard isAgent(address) else { return unknown }
                if disclose, let label = reading.peerNames[agentHandle(address)] {
                    return "an agent (" + clip(ChatSecretRedactor.redactText(label), 100) + ")"
                }
                return "an agent"
            }
        }
        func heardSpeaker(_ heard: Experience, quote: String, sender: String?) -> String {
            guard !quote.isEmpty, let attribution = heard.attribution else {
                return party(sender, disclose: !peer && disclosesRecentLifeWords(heard), unknown: "an unknown sender")
            }
            let speaker: String = switch attribution.speaker {
            case .owner: "the user"
            case .person: "a person"
            case .peer(let id): party("peer:" + id, disclose: true, unknown: "an agent")
            case .myself: "myself"
            case .helper: "a helper"
            case .body: "the app"
            case .unknown: attribution.evidence == .reported ? "a reported but unverified sender" : "an unknown sender"
            }
            let relay = attribution.relay
            if let id = relay.contactID, attribution.speaker != .peer(id: id) {
                return speaker + " through " + name("peer:" + id)
            }
            if let via = relay.via { return speaker + " via " + clip(ChatSecretRedactor.redactText(via), 100) }
            return speaker
        }
        func owed(_ rows: [Experience]) -> String {
            let open = rows.filter(disclosesRecentLifeWords).flatMap { row in row.owes.sorted { $0.key < $1.key }.filter { !$0.value.phase.isSettled }
                .map { $0.key + " to " + name($0.value.to) } }
            return open.isEmpty ? "" : "; still owe " + open.joined(separator: ", ")
        }
        let deliverySurfaces = ["deliver:mac": "Mac notification", "deliver:phone": "iPhone",
                                "deliver:telegram": "Telegram", "deliver:slack": "Slack"]
        var lines: [(at: Date, text: String)] = []
        var conversationPrefix: String?
        for row in reading.rows where ![.heard, .answer].contains(row.kind) || !SessionStrand.holds(row, in: reading.lineage) {
            guard let at = NativeTimestampFormat.parseISO8601FractionalFirst(row.at), at > since, at <= now,
                  !shown.contains(row.id), !thoughts.contains(row.id), !(row.kind == .heard && answered.contains(row.id)) else { continue }
            let ask = row.kind == .answer ? row.cause.compactMap { indexed[$0] }.first(where: { $0.kind == .heard }) : nil
            let source = ask ?? row
            let conversation = session(source) ?? session(row)
            guard conversation != scope, conversation != nil || ![.heard, .answer].contains(row.kind) else { continue }
            if conversation == Attention.stream && row.kind != .thought && row.kind != .happening { continue }
            let recordedDoor = source.evidence.first { $0.source == "door" }.map { AgentScreen.door($0.id) ?? $0.id }
            let elapsed = age(now.timeIntervalSince(at)) + " ago"
            if row.kind == .message, row.evidence.contains(where: { $0.source == "run" && indexed[Experience.answer(run: $0.id)] != nil }) {
                guard row.owes["deliver"]?.phase.isSettled == false else { continue }
                let door = row.addressedTo.first.map { to in
                    to.hasPrefix("route:") ? deliverySurfaces["deliver:" + to.dropFirst(6)] ?? "its door"
                        : name(to, disclose: !peer && disclosesRecentLifeWords(row))
                } ?? "its door"
                lines.append((at: at, text: "My answer has not reached \(door) yet, \(elapsed)"))
                continue
            }
            var line: String
            if row.kind == .thought {
                guard row.outcome?.thought?.isEvidence == true, let run = row.thought?.run, let answer = indexed[Experience.answer(run: run)],
                      let prose = answer.face?.words, !prose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let door = row.happening?.door ?? recordedDoor ?? conversation.map { "conversation:" + $0 } ?? row.addressedTo.first ?? "self"
                let disclose = disclosesRecentLifeWords(row)
                let due = !peer && disclose ? owed([row, answer]) : ""
                if due.isEmpty, reading.lineage.contains(answer.id) { continue }
                line = name(door, disclose: !peer && disclose) + ", thought, " + elapsed + ", I thought"
                if disclose {
                    let quote = words(answer)
                    if !quote.isEmpty { line += ": " + quote }
                }
                line += due
            } else {
                let destination = row.addressedTo.first { $0 == "person" || $0 == "self" || isAgent($0) }
                let contactConversation = source.face?.from == "self" && conversation.map { session in
                    source.steeredBy?.contains { handle in
                        handle.hasPrefix("peer:") && session.hasPrefix(ContactThread.prefix(owner: String(handle.dropFirst(5))))
                    } == true
                } == true
                let unverifiedSpeaker = contactConversation && !source.evidence.contains { $0.source == "speaker" && $0.id == "self" }
                let ownSend = row.kind == .message && destination.map(isAgent) == true && source.evidence.contains { $0.source == "agents/conversations" }
                let sender = unverifiedSpeaker ? nil : (source.face?.from ?? source.happening?.who ?? (ownSend ? "self" : nil))
                let speech = [.heard, .answer, .message].contains(row.kind)
                let agentConversation = speech && (contactConversation || sender.map(isAgent) == true
                    || (row.kind == .message && destination.map(isAgent) == true))
                let contactHappening = row.happening?.door.hasPrefix("contact:") == true
                let contactStatus = contactHappening && row.happening?.kind == .body
                let disclose = !peer && disclosesRecentLifeWords(row)
                let askWords = ask.map(words) ?? ""
                let rowWords = words(row)
                let acceptedDeliveries = row.owes.filter { $0.key.hasPrefix("deliver:") && $0.value.phase == .accepted }
                let deliveryLabels = disclose && row.kind == .message
                    ? acceptedDeliveries.keys.compactMap { deliverySurfaces[$0] }.sorted() : []
                var location: String
                if agentConversation || (contactHappening && row.happening?.kind == .returned) {
                    location = "in an agent conversation"
                } else if contactStatus { location = "on this Mac" }
                else if contactHappening { location = "on a contact door" }
                else if let door = row.happening?.door ?? recordedDoor {
                    location = "on " + name(door, disclose: disclose && disclosesRecentLifeWords(source))
                } else if !deliveryLabels.isEmpty {
                    location = "on " + deliveryLabels.joined(separator: " and ")
                } else if let conversation {
                    if disclose && disclosesRecentLifeWords(source) && (!askWords.isEmpty || !rowWords.isEmpty) {
                        let id = String(conversation.prefix(8))
                        location = "in conversation " + id
                        conversationPrefix = conversationPrefix ?? id
                    } else { location = "in another conversation" }
                } else if row.face?.row != nil { location = "as a notice" }
                else { location = "on an unrecorded door" }
                if location.hasPrefix("on "), let conversation, disclose && disclosesRecentLifeWords(source),
                   !askWords.isEmpty || !rowWords.isEmpty {
                    let id = String(conversation.prefix(8))
                    location += " in conversation " + id
                    conversationPrefix = conversationPrefix ?? id
                }
                if let ask {
                    let speaker = heardSpeaker(ask, quote: askWords, sender: sender)
                    let request = speaker == "myself" ? "I asked myself" : "\(speaker) asked"
                    line = "\(request), \(location), \(elapsed)"
                    if !askWords.isEmpty { line += ": " + askWords }
                    line += "; I answered"
                } else {
                    let action: String
                    switch row.kind {
                    case .heard:
                        action = "I heard from " + heardSpeaker(row, quote: rowWords, sender: sender)
                    case .answer:
                        action = "I answered " + party(destination, disclose: disclose, unknown: "an unknown sender")
                    case .message where row.owes["repair"] != nil:
                        action = "I recorded a repair obligation"
                    case .message where destination?.hasPrefix("agent:bot-run:") == true:
                        action = "My helper's result came back"
                    case .message:
                        let recipient = party(destination, disclose: disclose, unknown: "an unknown recipient")
                        let accepted = row.owes["accept"]?.phase == .accepted || row.owes["deliver"]?.phase == .accepted
                            || !acceptedDeliveries.isEmpty
                        if sender == "person" {
                            action = (accepted ? "The user sent a message to " : "The user had a message for ") + recipient
                        } else if sender == "self"
                                    || (destination == "person" && row.face?.row != nil && sender.map { !isAgent($0) } == true) {
                            action = (accepted ? "I sent a message to " : "I had a message for ") + recipient
                        } else {
                            let speaker = party(sender, disclose: disclose, unknown: "an unknown sender")
                            action = "A message from \(speaker)" + (accepted ? " was sent to " : " to ") + recipient
                        }
                    case .happening:
                        if contactStatus { action = "I noted a contact status update" }
                        else if sender == "world" { action = "I noted an update" }
                        else { action = "I noted an update from " + party(sender, disclose: disclose, unknown: "an unknown sender") }
                    default:
                        action = row.kind.rawValue
                    }
                    line = "\(action), \(location), \(elapsed)"
                }
                if !rowWords.isEmpty { line += ": " + rowWords }
                if disclose { line += owed([row] + (ask.map { [$0] } ?? [])) }
            }
            lines.append((at, clip(line, 4_200)))
        }
        let acts = disclosedActs(reading, peer: peer, shown: shown)
        lines += acts.suffix(actLines).map { act in
            let target = peer ? "" : (act.target.map { " → " + clip(ChatSecretRedactor.redactText(name($0)), 160) } ?? "")
            return (act.at, friendly(act.at, now: now) + " · " + act.door + " · " + act.outcome.domain + target + " · " + act.outcome.status)
        }
        if acts.count > actLines { lines.append((since, "+\(acts.count - actLines) more actions on other doors")) }
        lines += reading.actFailures.map { (now, $0) }
        if !reading.rowFailures.isEmpty {
            let failures = peer ? ["A recent-life experience row is unreadable."] : reading.rowFailures.map {
                clip(failureReason(ChatSecretRedactor.redactText($0)), wordCap)
            }
            lines += failures.map { (now, $0) }
        }
        var times: [String: Int] = [:], once: [(at: Date, text: String)] = []
        for line in lines.sorted(by: { $0.at > $1.at }) {
            if times[line.text] == nil { once.append(line) }
            times[line.text, default: 0] += 1
        }
        lines = once.map { line in
            let count = times[line.text] ?? 1
            return count > 1 ? (line.at, line.text + ", \(count) times") : line
        }
        var result: [String] = [], remaining = totalCap
        for line in lines {
            guard line.text.count + 1 <= remaining else { break }
            result.append(line.text)
            remaining -= line.text.count + 1
        }
        guard totalCap == turnTotalCap, clippedWords || result.count < lines.count else { return result }
        let id = conversationPrefix ?? "<8-char id>"
        let hint = "Shortened. Whole words: app {page:\"home\", item:\"elsewhere\"}; one conversation: "
            + "app {action:\"chat.search\", args:{session_id:\"\(id)\", sort:\"newest\", limit:12}}."
        var footer: String {
            let omitted = lines.count - result.count
            return omitted == 0 ? hint : hint + " (+\(omitted) lines left out)"
        }
        while footer.count + 1 > remaining, let last = result.popLast() {
            remaining += last.count + 1
        }
        result.append(footer)
        return result
    }
}
