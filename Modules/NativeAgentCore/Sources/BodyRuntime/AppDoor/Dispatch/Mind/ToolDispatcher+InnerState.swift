import DeskCore
import MacNerves
import MindCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatcher+InnerState.swift` | Read and project inner-state evidence, including retained axis:word history |

extension ToolDispatcher {

    func impl_inner_state(input: InnerStateArgs, surface: String, turn: Turn) async -> JSONValue {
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
        let state = Self.innerStateJSON(reading, requestedWindowHours: input.windowHours)
        guard case .object(var fields) = state else { return state }
        if detail == .full, reading.available, reading.detail != .full {
            fields["full_detail"] = .string("outside this turn's view: felt_moments is not read here, so its empty list says nothing; a turn with the user reads it")
        }
        if turn.untrustedSteering {
            fields["person_day"] = nil
            if !reading.available { fields["people"] = .array([]) }
        } else {
            do { fields["next_night"] = try await mind.nextNight() }
            catch { fields["next_night"] = .object(["state": .string("unavailable"), "reason": .string(error.localizedDescription)]) }
        }
        fields["on_screen"] = .string("This read is for me. page.show {\"page\":\"cognition\"} puts my current thoughts on the user's screen.")
        return .object(fields)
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

    static func innerStateJSON(
        _ reading: CognitiveInnerStateReading,
        requestedWindowHours: Double? = nil
    ) -> JSONValue {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let window = innerStateWindowFields(
            requested: requestedWindowHours, applied: reading.windowHours)

        let unavailableReason: String?
        switch reading.availability {
        case .available: unavailableReason = nil
        case .disabled: unavailableReason = "cognition is switched off"
        case .notRunning: unavailableReason = "the cognition runtime is not running"
        case .bootstrapFailed(let reason): unavailableReason = innerStateSafeText(reason, limit: 320)
        }
        if let unavailableReason {
            return .object([
                "status": .string(reading.availability == .disabled ? "ok" : "unavailable"),
                "available": .bool(false),
                "generated_at": .string(iso.string(from: reading.generatedAt)),
                "detail": .string(reading.detail.rawValue),
                "reason": .string(unavailableReason),
            ].merging(window) { current, _ in current })
        }

        var now: [String: JSONValue] = [:]
        now["felt"] = reading.fingerprint.map(JSONValue.string) ?? .null
        if !reading.feltHistory.isEmpty {
            now["felt_history"] = .array(reading.feltHistory.sorted { $0.key > $1.key }.map { at, words in
                .object(["at": .string(iso.string(from: Date(timeIntervalSince1970: at))),
                    "words": .string(words.contains("|")
                        ? words.split(separator: "|").compactMap { $0.split(separator: ":", maxSplits: 1).last.map(String.init) }.joined(separator: ", ")
                        : words)])
            })
        }
        if let named = reading.namedFeeling {
            now["named"] = .object(["name": .string(named.name.rawValue), "strength": .double((named.strength * 100).rounded() / 100),
                "since": .string(iso.string(from: named.at))])
        }
        now["about"] = reading.fingerprintSubject.map {
            .string(innerStateSafeText($0, limit: CognitiveInnerStateReading.careSubjectCharacters))
        } ?? .null
        func registerJSON(_ chosen: CognitiveChosenRegister) -> JSONValue {
            .object([
                "name": .string(innerStateSafeText(chosen.choice.name, limit: 80)),
                "stretch": .string(chosen.choice.stretch.rawValue),
                "until": chosen.choice.until.map { .string(iso.string(from: $0)) } ?? .null,
                "exchange_at": .string(iso.string(from: chosen.at)),
                "source": .string(innerStateSafeText(chosen.choice.source, limit: 240)),
            ])
        }
        now["chosen_register"] = reading.chosenRegister.map(registerJSON) ?? .null

        var body: [String: JSONValue] = [
            "words": .array(reading.chemistryWords.map(JSONValue.string)),
        ]
        body["fatigue"] = reading.fatigue.map(JSONValue.double) ?? .null
        body["time_of_day"] = reading.timeOfDayPhase.map(JSONValue.string) ?? .null

        var out: [String: JSONValue] = [
            "status": .string("ok"),
            "available": .bool(true),
            "generated_at": .string(iso.string(from: reading.generatedAt)),
            "detail": .string(reading.detail.rawValue),
            "now": .object(now),
            "mood": .object([
                "word": .string(reading.moodWord),
                "valence": .double(reading.moodValence),
                "basis": .int(Int64(reading.moodBasis)),
            ]),
            "disposition": .object([
                "word": .string(reading.dispositionWord),
                "valence": .double(reading.dispositionValence),
            ]),
            "body": .object(body),
            "felt_moments": .array(reading.feltNodes.map { node in
                .object([
                    "when": .string(iso.string(from: node.when)),
                    "age_hours": .double(
                        (reading.generatedAt.timeIntervalSince(node.when) / 3600 * 10).rounded() / 10),
                    "selection": .string(node.selection.rawValue),
                    "subject": node.subject.map {
                        .string(innerStateSafeText($0, limit: CognitiveInnerStateReading.careSubjectCharacters))
                    } ?? .null,
                    "valence": .double(node.valence),
                    "arousal": .double(node.arousal),
                    "warmth": .double(node.warmth),
                ])
            }),
            "expectations": .array(reading.expectations.map { expectation in
                .object([
                    "label": .string(innerStateSafeText(expectation.label, limit: CognitiveInnerStateReading.subjectLabelCharacters)),
                    "due": .string(iso.string(from: expectation.due)),
                    "valence_sign": .int(Int64(expectation.valenceSign)),
                ])
            }),
            "person_day": .object([
                "title": reading.personDayTitle.map { .string(innerStateSafeText($0, limit: 160)) } ?? .null,
                "claims": .array(reading.personDay.map { .string(innerStateSafeText($0, limit: 400)) }),
            ]),
            "toward": reading.toward.map { toward in
                var fields: [String: JSONValue] = [
                    "label": .string(innerStateSafeText(toward.label, limit: CognitiveInnerStateReading.subjectLabelCharacters)),
                    "source": .string(toward.sourceKind),
                    "valence_sign": .int(Int64(toward.valenceSign)),
                    "due": toward.due.map { .string(iso.string(from: $0)) } ?? .null,
                    "overdue": .bool(toward.isOverdue),
                ]
                if let startedAt = toward.peerStartedAt { fields["started_at"] = .string(iso.string(from: startedAt)) }
                return .object(fields)
            } ?? .null,
        ]
        out["cares"] = .array(reading.cares.map { care in
            .object([
                "id": .string(care.id.uuidString),
                "about": .string(innerStateSafeText(care.about, limit: CognitiveCare.aboutCharacters)),
                "depth": .string(care.depth),
                "with": .array(care.with.map { .string(innerStateSafeText($0, limit: 160)) }),
                "felt": care.felt.map { .string(innerStateSafeText($0, limit: CognitiveCare.feltCharacters)) } ?? .null,
                "charge": .double((care.charge * 100).rounded() / 100),
                "open": care.open.map { .string(innerStateSafeText($0, limit: CognitiveCare.openCharacters)) } ?? .null,
                "stance": care.stance.map { .string(innerStateSafeText($0, limit: CognitiveCare.stanceCharacters)) } ?? .null,
                "because": care.because.map { .string(innerStateSafeText($0, limit: CognitiveCare.stanceCharacters)) } ?? .null,
                "would_change_mind": care.wouldChangeMind.map { .string(innerStateSafeText($0, limit: CognitiveCare.stanceCharacters)) } ?? .null,
            ])
        })
        if reading.detail == .full {
            let lines = reading.growthWeek.isEmpty
                ? ["No changes recorded in the last 7 days."]
                : reading.growthWeek
            out["growth_week"] = .array(lines.map { .string(innerStateSafeText($0, limit: 400)) })
            out["care_history"] = .array(reading.story.map { .string(innerStateSafeText($0, limit: 400)) })
        }
        let knowledge = reading.selfKnowledge
        out["self_night"] = knowledge.map { .string(innerStateSafeText($0.night, limit: 160)) } ?? .null
        out["self_unavailable"] = reading.selfKnowledgeIssue.map { .string(innerStateSafeText($0, limit: 320)) } ?? .null
        out["people_unavailable"] = reading.carePeopleIssue.map { .string(innerStateSafeText($0, limit: 320)) } ?? .null
        if reading.detail == .full {
            out["register_choices"] = .array(reading.registerChoices.map(registerJSON))
            out["register_choices_unavailable"] = reading.registerChoicesIssue.map { .string(innerStateSafeText($0, limit: 320)) } ?? .null
        }
        out["traits"] = .array((knowledge?.traits ?? []).map { trait in
            .object([
                "when": .string(innerStateSafeText(trait.when, limit: 120)),
                "i_tend_to": .string(innerStateSafeText(trait.iTendTo, limit: 160)),
                "shown_by": .array(trait.shownBy.map(JSONValue.string)),
            ])
        })
        out["story"] = .array((knowledge?.story ?? []).map { entry in
            .object(["line": .string(innerStateSafeText(entry.line, limit: 400)),
                     "shown_by": .array(entry.shownBy.map(JSONValue.string))])
        })
        let people = knowledge?.people ?? []
        out["people"] = .array(people.prefix(reading.detail == .full ? CognitiveSelfKnowledge.maximumPeople : 2).map { person in
            .object(["person": .string(innerStateSafeText(person.person, limit: 120)),
                     "line": .string(innerStateSafeText(person.line, limit: 280))])
        })
        out["last_night"] = reading.dream.map { dream in
            .object([
                "mood": .string(dream.moodWord),
                "date": .string(dream.date),
            ])
        } ?? .null
        for (key, value) in window { out[key] = value }
        return .object(out)
    }

    static func innerStateWindowFields(
        requested: Double?, applied: Double
    ) -> [String: JSONValue] {
        var fields: [String: JSONValue] = [
            "window_hours": .double(applied),
            "window_hours_requested": .double(requested ?? applied),
            "window_hours_applied": .double(applied),
        ]
        guard let requested, requested != applied else { return fields }
        let maximum = CognitiveInnerStateReading.maximumWindowHours
        let minimum = CognitiveInnerStateReading.minimumWindowHours
        let bound = requested > maximum
            ? "the maximum window is \(Self.innerStateHours(maximum)) hours"
            : "the minimum window is \(Self.innerStateHours(minimum)) hour"
        fields["window_hours_note"] = .string(
            "you asked for \(Self.innerStateHours(requested)) hours; \(bound), "
                + "so this reading covers the last \(Self.innerStateHours(applied)) hours "
                + "and says nothing about anything older")
        return fields
    }

    static func innerStateHours(_ value: Double) -> String {
        Int(exactly: value).map(String.init) ?? String(value)
    }
}
