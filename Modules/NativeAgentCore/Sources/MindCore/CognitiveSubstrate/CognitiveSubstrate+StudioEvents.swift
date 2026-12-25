import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `CognitiveSubstrate+StudioEvents.swift` | Studio journal event, felt as the agent feels while writing it, its ingestion and cognitive delivery bus |

public extension CognitiveEvent {
    static let feltValenceMetadataKey = "feltValence"
    static let feltArousalMetadataKey = "feltArousal"
    static let studioStanceMetadataKey = "studioStance"

    var carriesMeasuredFeltValence: Bool {
        switch metadata[Self.feltValenceMetadataKey] {
        case .some(.double), .some(.int): true
        default: false
        }
    }
}

public struct StudioJournalFelt: Sendable, Equatable {
    public var valence: Double
    public var arousal: Double

    public static let still = StudioJournalFelt(valence: 0, arousal: 0)

}

public extension CognitiveSubstrate {

    static let studioJournalFeltCeiling = 0.7

    func studioJournalFelt(for entry: StudioJournalEntry) -> StudioJournalFelt {
        guard entry.stance.kind != .abstained else { return .still }
        let response = (entry.response ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !response.isEmpty else { return .still }
        let feeling = projectedAffect(at: dependencies.now(), dynamics: dynamics)
        var value = feeling.socialWarmth - 0.5 * feeling.uncertainty - 0.3 * feeling.taskPressure
        if entry.stance.kind == .open { value *= 0.5 }
        if entry.artifactRefs.isEmpty { value *= 0.5 }
        let ceiling = Self.studioJournalFeltCeiling
        let bounded = min(ceiling, max(-ceiling, value))
        return StudioJournalFelt(valence: bounded, arousal: abs(bounded).clamped01())
    }

    func studioJournalEvent(
        for entry: StudioJournalEntry
    ) throws -> CognitiveEvent? {
        let title = entry.work.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let subject = CognitiveSubjectReference(
            type: CognitiveSubjectReference.studioEntryType, id: entry.id,
            label: TextClipping.prefixOrWhole(title, maxCharacters: 120))
        guard let entryID = subject.studioEntryID else { return nil }
        let eventID = "studio_journal:\(entryID)"
        let felt = studioJournalFelt(for: entry)
        guard let occurredAt = NativeTimestampFormat.parseISO8601FractionalFirst(entry.recordedAt) else {
            throw CognitiveArtifactCodec.FieldFailure(path: "\(eventID).recordedAt")
        }
        let summary = "Journal entry on \(TextClipping.prefixOrWhole(title, maxCharacters: 120)) "
            + "— stance \(entry.stance.kind.rawValue)."
        return CognitiveEvent(
            id: eventID,
            kind: .assistantTurnCompleted,
            subject: subject,
            sourceClass: .selfReported,
            occurredAt: occurredAt,
            summary: summary,
            importance: abs(felt.valence).clamped01(),
            metadata: [
                CognitiveEvent.feltValenceMetadataKey: .double(felt.valence),
                CognitiveEvent.feltArousalMetadataKey: .double(felt.arousal),
                CognitiveEvent.studioStanceMetadataKey: .string(entry.stance.kind.rawValue),
                "studioOriginKind": .string(entry.origin.kind.rawValue),
            ]
        )
    }

    func ingestStudioJournalEntry(_ entry: StudioJournalEntry) async {
        do {
            guard let event = try studioJournalEvent(for: entry) else { return }
            await ingest(event)
        } catch {
            await recordReceipt(kind: "studio_journal.unavailable", payload: .object([
                "id": .string(entry.id), "error": .string(String(describing: error)),
            ]))
        }
    }
}

public actor StudioJournalCognitiveBus {
    public typealias Sink = @Sendable (StudioJournalEntry) async -> Void

    private var sink: Sink?
    private var warnedAboutMissingSink = false

    public init() {}

    public func install(_ value: @escaping Sink) {
        sink = value
        warnedAboutMissingSink = false
    }

    public func publish(_ entry: StudioJournalEntry) async {
        guard let sink else {
            if !warnedAboutMissingSink {
                warnedAboutMissingSink = true
                nativeLog(
                    "[studio] journal entry %@ filed with no cognitive sink installed — "
                        + "the entry is durable, but nothing put it on the bus. "
                        + "Install this runtime's studio journal sink at startup.",
                    entry.id
                )
            }
            return
        }
        await sink(entry)
    }
}
