import Foundation
import MindCore
import SenseCore
import NativeAgentCore
import PersistenceCore

// Blueprint: | `SubconsciousVitalsCheck.swift` | `SubconsciousVitalsCheck`: measured capsule, felt vocabulary and chemistry |


public struct SubconsciousVitalsCheck: TurnEvidenceDoctorCheck {
    public let id: String = "subconscious_vitals"
    public let title: String = "Subconscious Vitals"

    private let root: URL
    private let cache: DoctorScanCache

    private let pinnedHigh = 0.98
    private let pinnedLow = 0.02

    public init(
        root: URL = defaultDataRoot(),
        cacheTTL: TimeInterval = 60
    ) {
        self.root = root
        self.cache = DoctorScanCache(ttl: cacheTTL)
    }

    public func run(fresh: Bool) async -> CheckResult {
        await cache.read(fresh: fresh) { await measure(now: $0) }
    }


    private func measure(now moment: Date) async -> CheckResult {
        var sample = Sample()
        guard let window = DoctorWindowFloor.resolve(root: root, now: moment) else {
            return DoctorWindowFloor.unread(root: root, id: id, title: title)
        }
        let summary: TurnTraceScanSummary
        do {
            summary = try await TurnTraceWindowReader.scan(
                root: root,
                now: moment,
                floor: window.floor,
                kinds: ["context.snapshot"]
            ) { row in sample.observe(row) }
        } catch {
            return CheckResult(source: TurnTraceWindowReader.source,
                id: id, title: title, status: "fail",
                detail: "The experience record could not be read, so the agent's subconscious vitals are unmeasured \(window.describedAs): \(error).",
                harm: "The agent's subconscious behavior cannot be checked from the saved turns.")
        }

        let chemistry = readChemistry()
        if case .unreadable(let reason) = chemistry {
            return CheckResult(source: "cognition/organism_state.json",
                id: id, title: title, status: "fail",
                detail: "data/cognition/organism_state.json exists but \(reason), so the agent's chemistry is unmeasured.",
                harm: "The agent's saved body state cannot be read.",
                human_action: ToolFailureError.fileRepairInstruction(root.appendingPathComponent("cognition/organism_state.json"),
                    shape: "Recover a complete organism continuity document with all required fields from the retained bytes."))
        }

        let coverageDetail = summary.coverageDetail

        if summary.isEmptyFeed {
            return CheckResult(source: "\(TurnTraceWindowReader.source) and cognition/organism_state.json",
                id: id, title: title, status: "unmeasured",
                detail: "UNMEASURED \(window.describedAs) — no matching trace details were recorded; "
                    + chemistryLine(chemistry).sentence + coverageDetail + "."
            )
        }
        guard !sample.eligibleTurns.isEmpty else {
            return CheckResult(source: "\(TurnTraceWindowReader.source) and cognition/organism_state.json",
                id: id, title: title,
                status: summary.standing("unmeasured"),
                detail: "UNMEASURED \(window.describedAs) — \(summary.eventsRead) context.snapshot event(s)"
                    + " in window, but none on a capsule surface"
                    + " (\(Sample.capsuleSurfaces.sorted().joined(separator: "/"))), so the agent's subconscious behavior cannot be measured; "
                    + chemistryLine(chemistry).sentence + coverageDetail + ".",
                human_action: summary.recovery
            )
        }

        var parts: [String] = [window.describedAs, summary.windowCovered]

        sample.describe(into: &parts)
        let chemLine = chemistryLine(chemistry)
        parts.append(chemLine.sentence)

        parts.append(contentsOf: summary.coverageParts)

        return CheckResult(source: "\(TurnTraceWindowReader.source) and cognition/organism_state.json",
            id: id, title: title, status: summary.standing(chemLine.level ?? "ok"),
            detail: parts.joined(separator: "; ") + ".",
            human_action: summary.recovery
        )
    }


    private struct Sample {
        static let capsuleSurfaces: Set<String> = ["chat", "telegram", "ios"]
        let savedRutMarker = "let the moment pick the word"
        var eligibleTurns = Set<String>()
        var capsulePresent = 0
        var capsuleUnjudged = 0
        var feltCounts: [String: Int] = [:]
        var feltTurns = 0
        var soundTurns = 0
        var rutTurns = 0
        var innerLines: [String: Int] = [:]
        var innerTurns = 0
        var wordingTurns = 0
        var feelingFrameTurns = 0
        var feelingFrameBytes = 0
        var feelingFrameMaxBytes = 0

        mutating func observe(_ row: TurnTraceEvent) {
            let payload = row.payload.objectValue ?? [:]
            guard let surface = row.surface, Self.capsuleSurfaces.contains(surface) else { return }
            let key = row.turnId.isEmpty ? UUID().uuidString : row.turnId
            guard eligibleTurns.insert(key).inserted else { return }
            let flag = payload["containsCognitiveSubstrate"]?.boolValue
            let capsuleBytes = payload["cognitiveCapsuleBytes"]?.intValue
            if flag == true || (capsuleBytes ?? 0) > 0 {
                capsulePresent += 1
            } else if flag == nil && capsuleBytes == nil {
                capsuleUnjudged += 1
            }
            var wordingMeasured = false
            if case .object(let frame)? = payload["feelingFrame"], frame["complete"]?.boolValue == true,
               let paragraph = frame["paragraph"]?.stringValue, !paragraph.isEmpty,
               frame["bytes"]?.integerValue == Int64(paragraph.utf8.count),
               case .array(let words)? = frame["words"],
               words.allSatisfy({ $0.stringValue?.isEmpty == false }) {
                wordingMeasured = true
                feelingFrameTurns = min(feelingFrameTurns, Int.max - 1) + 1
                let bytes = paragraph.utf8.count
                feelingFrameBytes = min(feelingFrameBytes, Int.max - bytes) + bytes
                feelingFrameMaxBytes = max(feelingFrameMaxBytes, bytes)
                let felt = words.compactMap(\.stringValue).map { $0.lowercased() }
                if !felt.isEmpty { feltTurns = min(feltTurns, Int.max - 1) + 1 }
                for word in felt {
                    feltCounts[word] = min(feltCounts[word, default: 0], Int.max - 1) + 1
                }
            }
            if case .object(let cue)? = payload["cognitiveCue"], cue["truncated"]?.boolValue == false,
               let kind = cue["kind"]?.stringValue,
               let line = cue["line"]?.stringValue, !line.isEmpty {
                wordingMeasured = true
                if kind == "sound" {
                    soundTurns += 1
                    if line.hasPrefix(CognitiveSubstrate.soundCountPrefix)
                        || line.contains("- Sound: " + CognitiveSubstrate.soundCountPrefix)
                        || line.hasSuffix("repeatedly among replies still vivid to you")
                        || line.localizedCaseInsensitiveContains(savedRutMarker) {
                        rutTurns += 1
                    }
                }
                if kind == "inner" {
                    innerTurns += 1
                    innerLines[line.lowercased(), default: 0] += 1
                }
            }
            if wordingMeasured { wordingTurns = min(wordingTurns, Int.max - 1) + 1 }
        }

        func describe(into parts: inout [String]) {
            let judged = eligibleTurns.count - capsuleUnjudged
            if judged > 0 {
                let percent = Double(capsulePresent) / Double(judged) * 100
                unsafe parts.append(
                    String(
                        format: "capsule on %.1f%% of %d judged %@ turn(s)",
                        percent, judged, Self.capsuleSurfaces.sorted().joined(separator: "/")
                    )
                )
            } else {
                parts.append("capsule attachment UNMEASURED — no eligible turn could be judged")
            }
            if capsuleUnjudged > 0 {
                parts.append(
                    "\(capsuleUnjudged) turn(s) carried neither the capsule flag nor its"
                        + " byte count and were UNJUDGED rather than counted as missing"
                )
            }
            parts.append(
                "feeling paragraph measured on \(feelingFrameTurns) of \(eligibleTurns.count) turn(s);"
                    + " \(feelingFrameBytes) UTF-8 bytes in full, largest \(feelingFrameMaxBytes) bytes"
            )
            parts.append(
                "capsule wording measured on \(wordingTurns) of \(eligibleTurns.count) turn(s);"
                    + " missing or clipped wording is NOT MEASURED"
            )

            let feltTotal = feltCounts.values.reduce(0) { min($0, Int.max - $1) + $1 }
            if feltTotal > 0, let top = feltCounts.max(by: { lhs, rhs in
                lhs.value == rhs.value ? lhs.key > rhs.key : lhs.value < rhs.value
            }) {
                let share = Double(top.value) / Double(feltTotal) * 100
                unsafe parts.append(
                    String(
                        format: "felt vocabulary: %d word instance(s) over %d turn(s), %d distinct;"
                            + " heaviest \"%@\" at %.1f%%",
                        feltTotal, feltTurns, feltCounts.count, top.key, share
                    )
                )
            } else {
                parts.append("felt vocabulary UNMEASURED — no complete feeling paragraph supplied described feeling words")
            }

            if soundTurns > 0 {
                let percent = Double(rutTurns) / Double(soundTurns) * 100
                unsafe parts.append(
                    String(
                        format: "Sound rut line on %.1f%% of %d turn(s) with a Sound line",
                        percent, soundTurns
                    )
                )
            } else {
                parts.append("Sound line UNMEASURED — no turn yielded a readable Sound line")
            }

            if innerTurns > 0 {
                parts.append("\(innerLines.count) distinct Inner line(s) over \(innerTurns) turn(s)")
            } else {
                parts.append("Inner line NOT MEASURED — no turn yielded complete Inner wording")
            }
        }
    }

    private enum Chemistry {
        case unmeasured(String)
        case unreadable(String)
        case measured([String: Double])
    }

    private func readChemistry() -> Chemistry {
        do {
            guard let state = try NativeCognitionRuntime.bodyContinuity(root).read()?.chemicalState else {
                return .unmeasured("no data/cognition/organism_state.json")
            }
            return .measured(["agency": state.agency, "confidence": state.confidence,
                              "coherence": state.coherence, "warmth": state.warmth])
        } catch {
            return .unreadable("could not be read (\(error))")
        }
    }

    private func chemistryLine(
        _ chemistry: Chemistry
    ) -> (sentence: String, level: String?) {
        switch chemistry {
        case .unmeasured(let reason):
            return (
                "organism chemistry UNMEASURED — \(reason)",
                "unmeasured"
            )
        case .unreadable(let reason):
            return ("organism chemistry UNREADABLE — \(reason)", "unmeasured")
        case .measured(let dimensions):
            let rendered = dimensions
                .sorted { $0.key < $1.key }
                .map { unsafe String(format: "%@=%.2f", $0.key, $0.value) }
                .joined(separator: ", ")
            let pinned = dimensions
                .filter { $0.value >= pinnedHigh || $0.value <= ($0.key == "warmth" ? -pinnedHigh : pinnedLow) }
                .sorted { $0.key < $1.key }
            let sentence = "organism chemistry \(rendered)"
            guard !pinned.isEmpty else { return (sentence, nil) }
            let named = pinned
                .map { unsafe String(format: "%@=%.3f", $0.key, $0.value) }
                .joined(separator: ", ")
            return (
                sentence + "; PINNED at a rail: \(named)",
                nil
            )
        }
    }
}
