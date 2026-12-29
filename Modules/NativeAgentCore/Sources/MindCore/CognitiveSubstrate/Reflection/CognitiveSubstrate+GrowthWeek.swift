import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CognitiveSubstrate+GrowthWeek.swift` | `growthWeek`: frozen evidence for `growth-week.js` |

public struct CognitiveDispositionTransition: Sendable, Equatable {
    public var before: Double
    public var afterDecay: Double
    public var afterContribution: Double
    public var at: Date
    public var source: String

    public init(before: Double, afterDecay: Double, afterContribution: Double, at: Date, source: String) {
        self.before = before
        self.afterDecay = afterDecay
        self.afterContribution = afterContribution
        self.at = at
        self.source = source
    }

    func toJSON() -> JSONValue {
        .object([
            "before": .double(before),
            "afterDecay": .double(afterDecay),
            "afterContribution": .double(afterContribution),
            "at": .double(at.timeIntervalSince1970),
            "source": .string(source),
        ])
    }
}


public struct CognitiveGrowthWeek: Sendable, Equatable {
    public let projection: PartFaceSnapshot
    public var lines: [String] {
        if projection.status != .ready {
            return ["Growth week \(projection.status.rawValue): \(projection.error?.message ?? projection.status.rawValue)"]
        }
        return projection.face?.sections.flatMap { $0.rows.flatMap(Self.lines) } ?? []
    }

    private static func lines(_ row: PartFace.Row) -> [String] {
        let head = [row.title, row.value].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
        return [[head, row.detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")] + (row.rows ?? []).flatMap(lines)
    }
}

extension CognitiveSubstrate {
    struct GrowthWeekInput: Sendable {
        let proposals: [CognitiveSchemaProposal]
        let events: [CognitiveDevelopmentalTimelineEvent]
        let transitions: [CognitiveDispositionTransition]
        let end: Date
    }

    func growthWeekInput(at end: Date) -> GrowthWeekInput {
        GrowthWeekInput(proposals: Array(schemaProposals.values), events: Array(developmentalTimeline.values),
                        transitions: dispositionTransitions, end: end)
    }

    func growthWeek(input: GrowthWeekInput) async -> CognitiveGrowthWeek {
        let resolved = await schemaProposalSnapshot(from: input.proposals)
        let timeline = developmentalTimelineSnapshot(proposals: resolved, events: input.events, limit: 240)
        return await growthWeek(from: timeline, transitions: input.transitions, at: input.end)
    }

    public func growthWeek(from timeline: [CognitiveDevelopmentalTimelineEvent], at now: Date? = nil) async -> CognitiveGrowthWeek {
        await growthWeek(from: timeline, transitions: dispositionTransitions, at: now ?? dependencies.now())
    }

    private func growthWeek(from timeline: [CognitiveDevelopmentalTimelineEvent], transitions: [CognitiveDispositionTransition],
        at end: Date) async -> CognitiveGrowthWeek {
        let start = end.addingTimeInterval(-7 * 24 * 60 * 60)
        let events: [JSONValue] = timeline.filter { $0.occurredAt >= start && $0.occurredAt <= end }.map { event in
            .object([
                "id": .string(event.id.uuidString), "artifactId": event.artifactId.map { .string($0.uuidString) } ?? .null,
                "kind": .string(event.kind.rawValue), "title": .string(event.title), "summary": .string(event.summary),
                "at": .double(event.occurredAt.timeIntervalSince1970), "day": .string(NativeTimestampFormat.calendarDay(event.occurredAt)),
                "lineageId": .string(event.lineageId), "evidence": .array(event.externalEvidenceIds.map(JSONValue.string)),
                "outcome": event.outcome.map { .string($0.rawValue) } ?? .null,
            ])
        }
        let texts = timeline.flatMap { [$0.title,$0.summary] }
        var characterSet = Set<String>()
        for text in texts {
            let flat = text.replacingOccurrences(of:"\n",with:" ").trimmingCharacters(in:.whitespacesAndNewlines)
            for version in [text,flat] {
                for character in version {
                    let glyph = String(character)
                    if glyph.utf16.count > 1 { characterSet.insert(glyph) }
                }
            }
        }
        let clusters = characterSet.sorted { lhs,rhs in
            lhs.utf16.count != rhs.utf16.count ? lhs.utf16.count > rhs.utf16.count : lhs < rhs
        }
        let input: JSONValue = .object([
            "clusters": .array(clusters.map(JSONValue.string)),
            "events": .array(events),
            "transitions": .array(transitions.filter { $0.at >= start && $0.at <= end }.map { move in
                unsafe .object([
                    "source": .string(move.source),
                    "before": .string(String(format: "%.2f", move.before)),
                    "after": .string(String(format: "%.2f", move.afterContribution)),
                    "faded": .string(String(format: "%+.2f", move.afterDecay - move.before)),
                    "moved": .string(String(format: "%+.2f", move.afterContribution - move.afterDecay)),
                ])
            }),
        ])
        return CognitiveGrowthWeek(projection: await dependencies.growthProjection(input))
    }
}
