import DeskCore
import MacNerves
import MindCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatcher+InnerState.swift` | Read and project inner-state evidence, including retained axis:word history |

extension ToolDispatcher {

    func impl_inner_state(input: InnerStateArgs, surface: String, turn: Turn) async throws -> JSONValue {
        let requested = Self.innerStateWindowHours(input.windowHours)
        let detail: CognitiveInnerStateReading.Detail =
            (input.detail?.lowercased() == "full") ? .full : .compact

        guard let observer = providerLifecycleObserver,
              let mind = observer as? any InnerStateProviding else {
            return .object([
                "status": .string("unavailable"),
                "available": .bool(false),
                "reason": .string(
                    "no live cognition runtime is wired to this dispatcher; "
                        + "inner state can only be read from the running mind"),
            ])
        }

        let session = turn.verifiedSessionID
        let localUser = turn.origin == nil && turn.envelope?.agent == nil && turn.envelope?.declaredRemote == false
        let usersTurn = session.map { session in
            TurnRunner.isUsersTurn(surface: surface, sessionId: session, dataRoot: dataRoot, turn: turn)
        } ?? false
        let audience: CognitiveInnerStateReading.Audience
        if localUser || usersTurn {
            audience = .user
        } else if let session,
                  let speaker = TurnRunner.cognitivePeerSpeaker(sessionId: session, dataRoot: dataRoot, turn: turn),
                  !speaker.isEmpty, speaker != "agent" {
            audience = .peer(speaker)
        } else {
            audience = .unresolved
        }
        let request = CognitiveCapsuleRequest(
            surface: surface, userMessage: turn.userText ?? "", sessionId: session, turnKind: .live)
        let reading = await mind.innerStateReading(windowHours: requested, detail: detail, request: request, audience: audience)
        var night: NextNight?
        if !turn.untrustedSteering {
            do { night = try await NextNight(mind.nextNight()) }
            catch { night = NextNight(unavailable: error.localizedDescription) }
        }
        let onScreen = "This read is for me. page.show {\"page\":\"cognition\"} puts my current thoughts on the user's screen."
        if var closed = Self.innerStateClosed(reading) {
            closed["next_night"] = try night.map { .object(try $0.fields()) }
            closed["on_screen"] = .string(onScreen)
            return .object(closed)
        }
        var state = Self.innerState(reading, requestedWindowHours: input.windowHours, numbers: turn[CareNumbers.self])
        if detail == .full, reading.detail != .full {
            state.fullDetail = "outside this turn's view: felt_moments is not read here, so its empty list says nothing; a turn with the user reads it"
        }
        if turn.untrustedSteering { state.personDay = nil }
        state.nextNight = night
        state.onScreen = onScreen
        return try state.answer(status: "ok")
    }

    static func innerStateWindowHours(_ raw: Double?) -> Double {
        guard let raw, raw.isFinite else {
            return CognitiveInnerStateReading.defaultWindowHours
        }
        return min(
            CognitiveInnerStateReading.maximumWindowHours,
            max(CognitiveInnerStateReading.minimumWindowHours, raw))
    }

    static func innerStateSafeText(_ raw: String, limit: Int) -> String {
        promptSafeCapabilityText(
            ChatSecretRedactor.redactText(
                neutralizeToolUseMarkers(ToolCallParser.stripToolUseMarkers(raw))
            ),
            limit: limit
        )
    }

    static func neutralizeToolUseMarkers(_ raw: String) -> String {
        guard raw.contains("<") else { return raw }
        let pattern = #"</?\s*tool_(?:use|result)\b[^>]*>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return raw
        }
        var out = raw as NSString
        let matches = regex.matches(
            in: raw, options: [], range: NSRange(location: 0, length: out.length)
        )
        for match in matches.reversed() {
            let marker = out.substring(with: match.range)
            let neutral = marker
                .replacingOccurrences(of: "<", with: "[")
                .replacingOccurrences(of: ">", with: "]")
            out = out.replacingCharacters(in: match.range, with: neutral) as NSString
        }
        return out as String
    }

    private static func innerStateClosed(_ reading: CognitiveInnerStateReading) -> [String: JSONValue]? {
        let reason: String
        switch reading.availability {
        case .available: return nil
        case .disabled: reason = "cognition is switched off"
        case .notRunning: reason = "the cognition runtime is not running"
        case .bootstrapFailed(let failure): reason = innerStateSafeText(failure, limit: 320)
        }
        return ["status": .string(reading.availability == .disabled ? "ok" : "unavailable"), "available": .bool(false), "reason": .string(reason)]
    }

    private static func innerState(_ reading: CognitiveInnerStateReading, requestedWindowHours: Double?, numbers: CareNumbers?) -> InnerStateAnswer {
        func at(_ date: Date?) -> String? { date.map { NativeTimestampFormat.plainZulu($0) } }
        func safe(_ text: String?, _ limit: Int) -> String? { text.map { innerStateSafeText($0, limit: limit) } }
        func register(_ chosen: CognitiveChosenRegister) -> InnerStateAnswer.Register {
            .init(name: innerStateSafeText(chosen.choice.name, limit: 80), stretch: chosen.choice.stretch.rawValue, until: at(chosen.choice.until),
                  exchangeAt: NativeTimestampFormat.plainZulu(chosen.at), source: innerStateSafeText(chosen.choice.source, limit: 240))
        }
        let full = reading.detail == .full
        let knowledge = reading.selfKnowledge
        let history = reading.feltHistory.sorted { $0.key > $1.key }.map { stamp, words in
            InnerStateAnswer.Felt(at: NativeTimestampFormat.plainZulu(Date(timeIntervalSince1970: stamp)), words: words.contains("|")
                ? words.split(separator: "|").compactMap { $0.split(separator: ":", maxSplits: 1).last.map(String.init) }.joined(separator: ", ")
                : words)
        }
        let now = InnerStateAnswer.Now(felt: reading.fingerprint,
            about: safe(reading.fingerprintSubject, CognitiveInnerStateReading.careSubjectCharacters),
            named: reading.namedFeeling.map {
                .init(name: $0.name.rawValue, strength: ($0.strength * 100).rounded() / 100, since: NativeTimestampFormat.plainZulu($0.at))
            },
            chosenRegister: reading.chosenRegister.map(register), feltHistory: history.isEmpty ? nil : history)
        let toward = reading.toward.map { toward in
            InnerStateAnswer.Toward(label: innerStateSafeText(toward.label, limit: CognitiveInnerStateReading.subjectLabelCharacters),
                source: toward.sourceKind, valenceSign: toward.valenceSign, due: at(toward.due), overdue: toward.isOverdue,
                startedAt: at(toward.peerStartedAt))
        }
        let cares = reading.cares.map { care in
            let shown = numbers?.show(care.id, care.questions) ?? care.questions.indices.map { $0 + 1 }
            var open = safe(care.open, CognitiveCare.openCharacters)
            if let first = shown.first, first != 1 { open = open.map { "\(first). " + $0 } }
            let more = zip(shown, care.questions).dropFirst().map { number, question in
                InnerStateAnswer.OpenQuestion(number: number,
                    question: innerStateSafeText(question.text, limit: CognitiveCare.openCharacters), since: at(question.askedAt))
            }
            return InnerStateAnswer.Care(id: care.id.uuidString, about: innerStateSafeText(care.about, limit: CognitiveCare.aboutCharacters),
                depth: care.depth, with: care.with.map { innerStateSafeText($0, limit: 160) }, felt: safe(care.felt, CognitiveCare.feltCharacters),
                charge: (care.charge * 100).rounded() / 100, open: open,
                openSince: at(care.questions.first?.askedAt), alsoOpen: more.isEmpty ? nil : more,
                stance: safe(care.stance, CognitiveCare.stanceCharacters), because: safe(care.because, CognitiveCare.stanceCharacters),
                wouldChangeMind: safe(care.wouldChangeMind, CognitiveCare.stanceCharacters))
        }
        let moments = reading.feltNodes.map { node in
            InnerStateAnswer.FeltMoment(when: NativeTimestampFormat.plainZulu(node.when),
                ageHours: (reading.generatedAt.timeIntervalSince(node.when) / 3600 * 10).rounded() / 10,
                subject: safe(node.subject, CognitiveInnerStateReading.careSubjectCharacters), selection: node.selection.rawValue,
                valence: node.valence, arousal: node.arousal, warmth: node.warmth)
        }
        let growth = reading.growthWeek.isEmpty ? ["No changes recorded in the last 7 days."] : reading.growthWeek
        return InnerStateAnswer(now: now,
            mood: .init(word: reading.moodWord, valence: reading.moodValence, basis: reading.moodBasis),
            disposition: .init(word: reading.dispositionWord, valence: reading.dispositionValence, basis: nil),
            body: .init(words: reading.chemistryWords, fatigue: reading.fatigue, timeOfDay: reading.timeOfDayPhase),
            toward: toward, cares: cares, feltMoments: moments,
            expectations: reading.expectations.map {
                .init(label: innerStateSafeText($0.label, limit: CognitiveInnerStateReading.subjectLabelCharacters),
                      due: NativeTimestampFormat.plainZulu($0.due), valenceSign: $0.valenceSign)
            },
            personDay: .init(title: safe(reading.personDayTitle, 160), claims: reading.personDay.map { innerStateSafeText($0, limit: 400) }),
            people: (knowledge?.people ?? []).prefix(full ? CognitiveSelfKnowledge.maximumPeople : 2).map {
                .init(person: innerStateSafeText($0.person, limit: 120), line: innerStateSafeText($0.line, limit: 280))
            },
            peopleUnavailable: safe(reading.carePeopleIssue, 320),
            traits: (knowledge?.traits ?? []).map {
                .init(iTendTo: innerStateSafeText($0.iTendTo, limit: 160), when: innerStateSafeText($0.when, limit: 120), shownBy: $0.shownBy)
            },
            story: (knowledge?.story ?? []).map { .init(line: innerStateSafeText($0.line, limit: 400), shownBy: $0.shownBy) },
            selfNight: safe(knowledge?.night, 160), selfUnavailable: safe(reading.selfKnowledgeIssue, 320),
            lastNight: reading.dream.map { .init(mood: $0.moodWord, date: $0.date) },
            growthWeek: full ? growth.map { innerStateSafeText($0, limit: 400) } : nil,
            careHistory: full ? reading.story.map { innerStateSafeText($0, limit: 400) } : nil,
            registerChoices: full ? reading.registerChoices.map(register) : nil,
            registerChoicesUnavailable: full ? safe(reading.registerChoicesIssue, 320) : nil,
            generatedAt: NativeTimestampFormat.plainZulu(reading.generatedAt), detail: reading.detail.rawValue,
            windowHours: reading.windowHours, windowHoursNote: innerStateWindowNote(requested: requestedWindowHours, applied: reading.windowHours))
    }

    private static func innerStateWindowNote(requested: Double?, applied: Double) -> String? {
        guard let requested, requested != applied else { return nil }
        let maximum = CognitiveInnerStateReading.maximumWindowHours
        let minimum = CognitiveInnerStateReading.minimumWindowHours
        let bound = requested > maximum
            ? "the maximum window is \(innerStateHours(maximum)) hours"
            : "the minimum window is \(innerStateHours(minimum)) hour"
        return "you asked for \(innerStateHours(requested)) hours; \(bound), so this reading covers the last \(innerStateHours(applied)) hours "
            + "and says nothing about anything older"
    }

    static func innerStateHours(_ value: Double) -> String {
        Int(exactly: value).map(String.init) ?? String(value)
    }
}
