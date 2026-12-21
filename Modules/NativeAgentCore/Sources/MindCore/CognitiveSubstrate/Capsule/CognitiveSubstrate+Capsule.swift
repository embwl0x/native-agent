import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `CognitiveSubstrate+Capsule.swift` | `CognitiveSubstrate`: frozen cues, shared presence and presentation commits |

extension CognitiveSubstrate {
    public func compileFrozenCapsulePresentation(
        _ request: CognitiveCapsuleRequest,
        from read: CognitiveFrozenRead,
        remindedOf: CognitiveRecalledMoment? = nil,
        dreamTheme: CognitiveDreamTheme? = nil,
        gapItems: [String]? = nil,
        turn: Turn?
    ) -> CognitivePreparedCapsule {
        compileFrozenCapsulePresentation(
            request, from: read, remindedOf: remindedOf, dreamTheme: dreamTheme,
            gapItems: gapItems, felt: nil, fittingTrait: nil, unreadable: [], turn: turn)
    }

    private func compileFrozenCapsulePresentation(
        _ request: CognitiveCapsuleRequest,
        from read: CognitiveFrozenRead,
        remindedOf: CognitiveRecalledMoment?,
        dreamTheme: CognitiveDreamTheme?,
        gapItems: [String]?,
        felt: (signals: FeltSignals, fingerprint: FeltLineRender?)?,
        fittingTrait: String?,
        unreadable: [String],
        turn: Turn?
    ) -> CognitivePreparedCapsule {
        guard read.configuration.enabled,
              read.configuration.capsuleInjectionEnabled,
              request.mode != .off else {
            return CognitivePreparedCapsule(
                capsule: CognitiveCapsule(
                    generatedAt: read.fixedAt,
                    mode: .off,
                    dynamicContext: "",
                    provenanceNodeIds: [],
                    truncated: false
                )
            )
        }
        let maximumCharacters = min(
            read.configuration.maximumCapsuleCharacters,
            max(0, request.maximumCharacters ?? read.configuration.maximumCapsuleCharacters)
        )
        guard maximumCharacters > 0 else {
            return CognitivePreparedCapsule(
                capsule: CognitiveCapsule(
                    generatedAt: read.fixedAt,
                    mode: request.mode,
                    dynamicContext: "",
                    provenanceNodeIds: [],
                    truncated: true
                )
            )
        }
        let items = read.workspace.items.filter { capsuleEligibleWorkspaceNode($0.node) }
        let expectedPresentationState = read.capsulePresentationState
        var nextPresentationState = expectedPresentationState
        var cueWhy = CapsuleCueWhy()
        let expression = innerStateCapsuleLines(
            from: items,
            request: request,
            at: read.fixedAt,
            frozenRead: read,
            remindedOf: remindedOf,
            dreamTheme: dreamTheme,
            gapItems: gapItems,
            felt: felt,
            presentationState: &nextPresentationState,
            why: &cueWhy,
            turn: turn
        )
        let selfReading: CognitiveTurnSelf? = request.mode == .inject && request.resolvedTurnKind == .live
            ? turnSelf(for: request.speaker, from: read, among: Self.capsuleReachableCares(for: request, from: read),
                       fitting: fittingTrait) : nil
        let selfLines = [selfReading?.trait.map { "- Who you are: " + $0 }, selfReading?.withPerson.map { "- With them: " + $0 }]
            .compactMap { $0 }
        let registerLine = read.affect.chosenRegister.flatMap { chosen -> String? in
            guard chosen.isActive(in: request.sessionId, at: read.fixedAt) else { return nil }
            return "Your chosen register: " + capsuleLineText(chosen.choice.name, maxCharacters: 80) + "."
        }
        let unreadableLines = Array(Set(unreadable + [selfReading?.unavailable].compactMap { $0 }))
            .sorted().map(Self.unreadableCueLine)
        func fitPresented(_ presented: [String]) -> CapsuleLineFit {
            let framed = presented.prefix { $0.hasPrefix(CognitiveFeelingFrame.header) }.count
            let dynamicLines = [registerLine].compactMap { $0 } + presented.prefix(framed) + selfLines
                + presented.dropFirst(framed) + unreadableLines
            return fitCapsuleLines(dynamicLines, maxCharacters: maximumCharacters)
        }
        var candidateLines = expression.lines
        let presented = Self.capsulePresentationLines(candidateLines, surface: request.surface)
        var frame = expression.frame
        var fit = fitPresented(presented)
        var recallInFrame: String?
        if let withRecall = expression.frameWithRecall, let reminder = expression.reminderLine,
           presented.contains(reminder) {
            let originalFrame = frame.promptText
            let combined = presented.filter { $0 != reminder }.map {
                $0 == originalFrame ? withRecall.promptText : $0
            }
            let combinedFit = fitPresented(combined)
            if combinedFit.delivered(withRecall.promptText) {
                cueWhy.sources[withRecall.promptText] = cueWhy.sources[originalFrame]
                candidateLines = candidateLines.map { $0 == originalFrame ? withRecall.promptText : $0 }
                frame = withRecall
                fit = combinedFit
                recallInFrame = reminder
            }
        }
        let capsule = assembledCapsule(
            request, at: read.fixedAt, fit: fit,
            feelingFrame: frame,
            workspaceItems: items)
        let turnKind = request.resolvedTurnKind
        let commit: CognitiveCapsulePresentationCommit?
        if turnKind == .live, request.mode == .inject {
            Self.keepUnshownCuesOwed(
                candidateLines: candidateLines,
                fit: fit, frame: frame, rutLine: expression.rutLine, recallInFrame: recallInFrame != nil,
                expected: expectedPresentationState,
                next: &nextPresentationState)
            if let line = expression.echo.line, fit.delivered(line) {
                nextPresentationState.lastSoundEchoNodeIds = expression.echo.sourceNodeIds
            }
            commit = CognitiveCapsulePresentationCommit(
                mindEpoch: read.mindEpoch,
                fixedAt: read.fixedAt,
                expected: expectedPresentationState,
                next: nextPresentationState,
                feelingFrameShown: capsule.feelingFrame != nil,
                soundRutShown: expression.rutLine.map(fit.delivered) == true
            )
        } else {
            commit = nil
        }
        return CognitivePreparedCapsule(
            capsule: capsule,
            presentationCommit: commit,
            why: Self.cueWhyPayload(
                candidateLines: candidateLines, fit: fit, why: cueWhy, recallInFrame: recallInFrame,
                signature: Self.associationSignature(request.userMessage)))
    }

    private func assembledCapsule(
        _ request: CognitiveCapsuleRequest,
        at now: Date,
        fit: CapsuleLineFit,
        feelingFrame: CognitiveFeelingFrame,
        workspaceItems: [CognitiveWorkspaceItem]
    ) -> CognitiveCapsule {
        return CognitiveCapsule(
            generatedAt: now,
            mode: request.mode,
            dynamicContext: fit.text,
            provenanceNodeIds: unique(workspaceItems.map(\.id)),
            truncated: fit.truncated,
            sourcePeerIds: CognitiveReflectionCause.unionPeerIds(workspaceItems.map {
                Self.peerIdentity(metadata: $0.node.metadata, dataRoot: conversationDataRoot).map { [$0] } ?? []
            }),
            feelingFrame: fit.delivered(feelingFrame.promptText) ? feelingFrame : nil
        )
    }

    private static func keepUnshownCuesOwed(
        candidateLines: [String],
        fit: CapsuleLineFit,
        frame: CognitiveFeelingFrame,
        rutLine: String?,
        recallInFrame: Bool,
        expected: CognitiveCapsulePresentationState,
        next: inout CognitiveCapsulePresentationState
    ) {
        let shownKinds = Set(candidateLines.filter(fit.delivered).map(CapsuleCueKind.init(line:)))
        if !shownKinds.contains(.since) {
            next.lastSessionBridgeAt = expected.lastSessionBridgeAt
        } else {
            next.owedSinceGap = nil
        }
        if let rutLine, !fit.delivered(rutLine) {
            next.soundRutSignature = expected.soundRutSignature
            next.soundRutLastSurfacedAt = expected.soundRutLastSurfacedAt
            next.soundRutTurnsSinceSurfaced = expected.soundRutTurnsSinceSurfaced
            next.soundRutEarlyRepeatSpent = expected.soundRutEarlyRepeatSpent
        }
        if !fit.delivered(frame.promptText) {
            next.fingerprintFamily = expected.fingerprintFamily
            next.feltShown = expected.feltShown
        }
        if !shownKinds.contains(.dream) {
            next.dreamThemeSurfaced = expected.dreamThemeSurfaced
        }
        if !shownKinds.contains(.remindedOf) {
            if !recallInFrame { next.remindedOfSurfaced = expected.remindedOfSurfaced }
            next.remindedOfLastSurfacedAt =
                expected.remindedOfLastSurfacedAt
            next.remindedOfTurnsSinceSurfaced =
                expected.remindedOfTurnsSinceSurfaced
        }
    }

    private func innerStateCapsuleLines(
        from workspaceItems: [CognitiveWorkspaceItem],
        request: CognitiveCapsuleRequest,
        at now: Date,
        frozenRead: CognitiveFrozenRead,
        remindedOf: CognitiveRecalledMoment? = nil,
        dreamTheme: CognitiveDreamTheme? = nil,
        gapItems: [String]? = nil,
        felt: (signals: FeltSignals, fingerprint: FeltLineRender?)? = nil,
        presentationState: inout CognitiveCapsulePresentationState,
        why: inout CapsuleCueWhy,
        turn: Turn?
    ) -> (lines: [String], frame: CognitiveFeelingFrame, frameWithRecall: CognitiveFeelingFrame?,
          reminderLine: String?, rutLine: String?, echo: SoundEchoSelection) {
        let dyn = frozenRead.personalityDynamics
        let signals = felt?.signals ?? feltSignalsForCapsule(
            from: workspaceItems,
            request: request,
            frozenRead: frozenRead
        )
        let mode = frozenRead.configuration.enabled
            ? signals.flatMap { Self.feltMode($0, intensityFloor: dyn.feltIntensityFloor) }
            : nil
        let gapOpened = request.fromUser
            ? Self.sinceGapOpened(
                presentationState, previousUserTurn: request.previousUserTurnAt,
                usualQuiet: request.usualQuietSincePreviousUserTurn, dynamics: dyn, at: now) : nil
        let since = feltSessionBridgeLine(
            from: frozenRead,
            presentationState: &presentationState,
            fromUser: request.fromUser,
            previousUserTurn: request.previousUserTurnAt,
            usualQuiet: request.usualQuietSincePreviousUserTurn,
            gapItems: gapItems
        )
        if let since, let gapOpened {
            why.sources[since] = "gap:\(String(format: "%.0f", (now.timeIntervalSince(gapOpened) / 3_600).rounded()))h"
        }
        let echo = signals.map { signals in soundEchoSelection(
            from: frozenRead,
            mode: mode,
            roomValence: signals.valence,
            currentSessionId: request.sessionId,
            surface: request.surface,
            emitReceipts: request.mode == .inject,
            turn: turn
        ) } ?? .silent
        let rutSpeaks = soundRutAwarenessShouldSpeak(
            signature: echo.wornSignature,
            at: now,
            dynamics: dyn,
            presentationState: &presentationState,
            fedAgain: echo.rutFedAgain
        )
        let rutLine = rutSpeaks ? echo.rutLine : nil

        let fingerprint: FeltLineRender?
        if let felt {
            fingerprint = felt.fingerprint
        } else if let signals {
            fingerprint = feltFingerprintLine(
                signals: signals,
                workspaceItems: workspaceItems,
                reachable: Self.capsuleReachableCares(for: request, from: frozenRead),
                request: request,
                from: frozenRead,
                turn: turn
            )
        } else { fingerprint = nil }
        let feeling = feelingFrame(
            request: request, read: frozenRead,
            leadWord: fingerprint?.leadWord, counterWord: fingerprint?.counterWord,
            object: fingerprint?.object,
            presentationState: &presentationState, turn: turn, recalledMoment: remindedOf)
        let frame = feeling.frame
        if let source = fingerprint?.counterSource, let word = fingerprint?.counterWord, frame.words.contains(word) {
            why.sources[frame.promptText] = source
        }
        var remindedSpoken: String?
        if let remindedOf,
           let line = remindedOfCapsuleLine(for: remindedOf, at: now) {
            remindedSpoken = line
            why.sources[line] = "care:" + remindedOf.careID.uuidString
            why.scores[line] = remindedOf.score
            presentationState.remindedOfSurfaced[remindedOf.id] = now
            Self.boundRemindedOfLedger(&presentationState.remindedOfSurfaced)
            presentationState.remindedOfLastSurfacedAt = now
            presentationState.remindedOfTurnsSinceSurfaced = 0
        }
        var dreamSpoken: String?
        if let dreamTheme, let line = dreamCapsuleLine(for: dreamTheme) {
            dreamSpoken = line
            why.sources[line] = "dream:" + dreamTheme.id
            why.scores[line] = dreamTheme.score
            presentationState.dreamThemeSurfaced[dreamTheme.id] = now
            Self.boundDateLedger(&presentationState.dreamThemeSurfaced)
        }
        let ordered: [String?] = [
            frame.promptText,
            since, remindedSpoken,
            dreamSpoken,
            echo.line, rutLine,
        ]
        return (dedupedCapsuleLines(ordered.compactMap { $0 }), frame, feeling.withRecall, remindedSpoken, rutLine, echo)
    }

    struct CapsuleCueWhy: Sendable {
        var sources: [String: String] = [:]
        var scores: [String: Double] = [:]
    }

    private enum CapsuleCueKind: String {
        case since, remindedOf = "reminded_of", sound, dream, felt

        init(line: String) {
            if line.hasPrefix("- Since:") { self = .since }
            else if line.hasPrefix("- Reminded of:") { self = .remindedOf }
            else if line.hasPrefix("- Sound:") { self = .sound }
            else if line.hasPrefix("- Dream:") { self = .dream }
            else { self = .felt }
        }
    }

    private static func cueWhyPayload(
        candidateLines: [String],
        fit: CapsuleLineFit,
        why: CapsuleCueWhy,
        recallInFrame: String?,
        signature: [String]
    ) -> JSONValue {
        func shown(_ line: String) -> Bool {
            recallInFrame == line || fit.delivered(line)
        }
        func row(_ line: String, rank: Int) -> JSONValue {
            var fields: [String: JSONValue] = [
                "rank": .int(Int64(rank)), "kind": .string(CapsuleCueKind(line: line).rawValue),
                "text": .string(String(line.prefix(120))), "shown": .bool(shown(line)),
            ]
            if let source = why.sources[line] { fields["source"] = .string(source) }
            if let score = why.scores[line] { fields["score"] = .double((score * 1000).rounded() / 1000) }
            return .object(fields)
        }
        let shownRows = candidateLines.enumerated().filter { shown($0.element) }
        return .object([
            "lane": .string("cue"),
            "signature": .array(signature.map { .string($0) }),
            "candidates": .array(candidateLines.prefix(10).enumerated().map { row($1, rank: $0 + 1) }),
            "shown": .array(shownRows.map { row($0.element, rank: $0.offset + 1) }),
            "winner": shownRows.first.map { row($0.element, rank: $0.offset + 1) } ?? .null,
        ])
    }

    static func capsulePresentationLines(_ ordered: [String], surface: String) -> [String] {
        guard surface != cadenceExemptCapsuleSurface else { return ordered }
        let frame = ordered.filter { $0.hasPrefix(CognitiveFeelingFrame.header) }
        let sound = ordered.filter { $0.hasPrefix("- Sound:") }
        let continuity = ordered.first {
            !$0.hasPrefix(CognitiveFeelingFrame.header) && !$0.hasPrefix("- Sound:")
        }
        return frame + sound + [continuity].compactMap { $0 }
    }

    private func dedupedCapsuleLines(_ lines: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for line in lines {
            let key = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if seen.insert(key).inserted { out.append(line) }
        }
        return out
    }

    public func prepareFrozenCapsulePresentation(
        _ request: CognitiveCapsuleRequest,
        at fixedAt: Date,
        turn: Turn
    ) async -> CognitivePreparedCapsule? {
        let requestTurnKind = request.resolvedTurnKind
        guard requestTurnKind == .live || request.allowNonLiveProjection else { return nil }
        let read = frozenRead(at: fixedAt)
        let reachableCares = Self.capsuleReachableCares(for: request, from: read)
        async let recallRead = {
            var felt: (signals: FeltSignals, fingerprint: FeltLineRender?)?
            var unreadable: [String] = []
            let moment = await self.remindedOfMoment(for: request, from: read, among: reachableCares, felt: &felt, unreadable: &unreadable, turn: turn)
            return (moment, felt, unreadable)
        }()
        async let dreamRead = {
            var unreadable: [String] = []
            let cue = await self.dreamThemeCue(for: request, from: read, unreadable: &unreadable)
            return (cue, unreadable)
        }()
        async let gapRead = {
            var unreadable: [String] = []
            let items = await self.sinceGapItems(for: request, from: read, unreadable: &unreadable)
            return (items, unreadable)
        }()
        async let traitRead = {
            var unreadable: [String] = []
            let line = await self.fittingTrait(for: request, from: read, among: reachableCares, unreadable: &unreadable, turn: turn)
            return (line, unreadable)
        }()
        let (recall, dream, gap, trait) = await (recallRead, dreamRead, gapRead, traitRead)
        guard !forgettingInFlight, mindEpoch == read.mindEpoch else { return nil }
        let remindedOf = recall.0.flatMap { revalidatedRemindedOf($0, against: read) }
        let prepared = compileFrozenCapsulePresentation(
            request, from: read, remindedOf: remindedOf,
            dreamTheme: dream.0, gapItems: gap.0,
            felt: recall.1, fittingTrait: trait.0,
            unreadable: dream.1 + gap.1 + recall.2 + trait.1, turn: turn)
        guard prepared.capsule.mode == .inject else { return nil }
        return prepared
    }

    @discardableResult
    public func applyCapsulePresentationCommit(
        _ commit: CognitiveCapsulePresentationCommit,
        turn: Turn
    ) -> Bool {
        guard !forgettingInFlight, commit.mindEpoch == mindEpoch else {
            TurnTraceBus.fireFromContext(kind: "cognition.capsule_commit_refused", payload: .object([
                "preparedMindEpoch": .string(String(commit.mindEpoch)),
                "currentMindEpoch": .string(String(mindEpoch)), "clearInFlight": .bool(forgettingInFlight),
            ]), turn: turn)
            return false
        }
        guard Self.presentationCommitIdentity(capsulePresentationState)
                == Self.presentationCommitIdentity(commit.expected) else { return false }
        var next = commit.next
        next.fingerprintFamily = capsulePresentationState.fingerprintFamily
        next.feltShown = capsulePresentationState.feltShown
        next.feltHistory = capsulePresentationState.feltHistory
        if next.lastSoundEchoNodeIds == commit.expected.lastSoundEchoNodeIds {
            next.lastSoundEchoNodeIds = capsulePresentationState.lastSoundEchoNodeIds
        }
        if !commit.soundRutShown {
            next.soundRutTurnsSinceSurfaced = capsulePresentationState.soundRutTurnsSinceSurfaced
        }
        if next.remindedOfLastSurfacedAt == commit.expected.remindedOfLastSurfacedAt {
            next.remindedOfTurnsSinceSurfaced = capsulePresentationState.remindedOfTurnsSinceSurfaced
        } else {
            next.remindedOfTurnsSinceSurfaced = 0
        }
        guard next != capsulePresentationState else { return true }
        let before = capsulePresentationArtifactPayload(at: commit.fixedAt)
        capsulePresentationState = next
        if before != capsulePresentationArtifactPayload(at: commit.fixedAt) { capsulePresentationDirty = true }
        return true
    }

    public func applyReplyFeelingCommit(_ commit: CognitiveCapsulePresentationCommit) async {
        guard !forgettingInFlight, commit.mindEpoch == mindEpoch, commit.feelingFrameShown else { return }
        let comparison = Self.mergeFeelingFingerprints(
            saved: capsulePresentationState.fingerprintFamily, delivered: commit.next.fingerprintFamily)
        if capsulePresentationState.fingerprintFamily != comparison {
            capsulePresentationState.fingerprintFamily = comparison
            capsulePresentationDirty = true
        }
        capsulePresentationState.feltShown = commit.next.feltShown
        let now = dependencies.now()
        if let words = commit.next.feltShown, capsulePresentationState.feltHistory.max(by: { $0.key < $1.key })?.value != words {
            capsulePresentationState.feltHistory[now.timeIntervalSince1970.rounded()] = TextClipping.prefixOrWhole(words, maxCharacters: 240)
            for stale in capsulePresentationState.feltHistory.keys.sorted().dropLast(CognitiveCapsulePresentationState.feltHistoryCapacity) {
                capsulePresentationState.feltHistory[stale] = nil
            }
            capsulePresentationDirty = true
        }
        await flushCapsulePresentationIfNeeded(at: now)
    }


    func capsulePresentationArtifactPayload(at now: Date) -> JSONValue {
        var object: [String: JSONValue] = [
            "updatedAt": .double(now.timeIntervalSince1970),
            "soundRutTurnsSinceSurfaced": .int(Int64(capsulePresentationState.soundRutTurnsSinceSurfaced)),
            "remindedOfTurnsSinceSurfaced": .int(Int64(capsulePresentationState.remindedOfTurnsSinceSurfaced)),
        ]
        if let remindedOfLastSurfacedAt = capsulePresentationState.remindedOfLastSurfacedAt {
            object["remindedOfLastSurfacedAt"] = .double(remindedOfLastSurfacedAt.timeIntervalSince1970)
        }
        if !capsulePresentationState.remindedOfSurfaced.isEmpty {
            object["remindedOfSurfaced"] = .object(capsulePresentationState.remindedOfSurfaced.mapValues { .double($0.timeIntervalSince1970) })
        }
        if !capsulePresentationState.lastSoundEchoNodeIds.isEmpty {
            object["lastSoundEchoNodeIds"] = .array(capsulePresentationState.lastSoundEchoNodeIds
                .map(\.uuidString).sorted().map(JSONValue.string))
        }
        if let signature = capsulePresentationState.soundRutSignature {
            object["soundRutSignature"] = .string(TextClipping.prefixOrWhole(signature, maxCharacters: 240))
        }
        if let surfacedAt = capsulePresentationState.soundRutLastSurfacedAt {
            object["soundRutLastSurfacedAt"] = .double(surfacedAt.timeIntervalSince1970)
        }
        if capsulePresentationState.soundRutEarlyRepeatSpent {
            object["soundRutEarlyRepeatSpent"] = .bool(true)
        }
        if let owedSinceGap = capsulePresentationState.owedSinceGap {
            object["owedSinceGap"] = .double(owedSinceGap.timeIntervalSince1970)
        }
        if let lastSessionBridgeAt = capsulePresentationState.lastSessionBridgeAt {
            object["lastSessionBridgeAt"] = .double(lastSessionBridgeAt.timeIntervalSince1970)
        }
        if !capsulePresentationState.dreamThemeSurfaced.isEmpty {
            object["dreamThemeSurfaced"] = .object(capsulePresentationState.dreamThemeSurfaced.mapValues { .double($0.timeIntervalSince1970) })
        }
        if let family = capsulePresentationState.fingerprintFamily {
            object["fingerprintFamily"] = .string(family)
        }
        if !capsulePresentationState.feltHistory.isEmpty {
            object["feltHistory"] = .object(Dictionary(uniqueKeysWithValues: capsulePresentationState.feltHistory.map {
                (String(Int($0.key)), JSONValue.string($0.value))
            }))
        }
        return .object(object)
    }

    public func flushCommittedCapsulePresentation(at now: Date) async {
        guard configuration.enabled, configuration.capsuleInjectionEnabled else { return }
        await flushCapsulePresentationIfNeeded(at: now)
    }

    func flushCapsulePresentationIfNeeded(at now: Date) async {
        guard capsulePresentationDirty else { return }
        do { try await persistCapsulePresentationChecked(at: now) }
        catch {  }
    }

    func persistCapsulePresentationChecked(at now: Date) async throws {
        let epoch = mindEpoch
        capsulePresentationDirty = false
        guard configuration.persistenceEnabled else { return }
        do {
            try await checkingPersistence("capsule_presentation") {
                try await persistArtifactChecked(
                    epoch: epoch,
                    kind: "capsule_presentation",
                    id: stableArtifactID("capsule_presentation"),
                    status: "current",
                    score: 0,
                    payload: capsulePresentationArtifactPayload(at: now)
                )
            }
        } catch {
            try requireMindEpoch(epoch)
            capsulePresentationDirty = true
            throw error
        }
    }

    func restoreCapsulePresentation(from payloads: [JSONValue]) {
        guard case .object(let object)? = payloads.first else { return }
        let echoNodeIds = object["lastSoundEchoNodeIds"]?.arrayValue ?? []
        capsulePresentationState.lastSoundEchoNodeIds = Set(echoNodeIds.compactMap {
            $0.stringValue.flatMap(UUID.init(uuidString:))
        })
        capsulePresentationState.soundRutSignature = object["soundRutSignature"]?.stringValue
            .flatMap { $0.contains(":") ? $0 : nil }
        capsulePresentationState.soundRutLastSurfacedAt = dateValue(object["soundRutLastSurfacedAt"])
        capsulePresentationState.soundRutEarlyRepeatSpent = object["soundRutEarlyRepeatSpent"] == .bool(true)
            && capsulePresentationState.soundRutSignature != nil
        capsulePresentationState.soundRutTurnsSinceSurfaced = min(
            max(0, Int(exactly: (object["soundRutTurnsSinceSurfaced"]?.numberValue(coercingStrings: false, finiteOnly: false) ?? 0).rounded(.towardZero)) ?? 0),
            Self.soundRutTurnCounterCap
        )
        capsulePresentationState.remindedOfLastSurfacedAt = dateValue(object["remindedOfLastSurfacedAt"])
        capsulePresentationState.fingerprintFamily = object["fingerprintFamily"]?.stringValue
        if case .object(let lines)? = object["feltHistory"] {
            capsulePresentationState.feltHistory = Dictionary(lines.compactMap { key, value in
                Int(key).flatMap { at in value.stringValue.map { (Double(at), $0) } }
            }, uniquingKeysWith: { first, _ in first })
        }
        capsulePresentationState.remindedOfTurnsSinceSurfaced = min(Self.soundRutTurnCounterCap,
            max(0, Int(exactly: (object["remindedOfTurnsSinceSurfaced"]?.numberValue(coercingStrings: false, finiteOnly: false) ?? 0).rounded(.towardZero))
                ?? 0))
        var recalled: [String: Date] = [:]
        if case .object(let moments)? = object["remindedOfSurfaced"] {
            for (key, value) in moments where key.utf8.count <= 120 {
                guard let at = value.numberValue(coercingStrings: false, finiteOnly: false), at.isFinite else { continue }
                recalled[key] = Date(timeIntervalSince1970: at)
            }
        }
        Self.boundRemindedOfLedger(&recalled)
        capsulePresentationState.remindedOfSurfaced = recalled
        capsulePresentationState.owedSinceGap = dateValue(object["owedSinceGap"])
        capsulePresentationState.lastSessionBridgeAt = dateValue(object["lastSessionBridgeAt"])
        if case .object(let dreams)? = object["dreamThemeSurfaced"] {
            var restored: [String: Date] = [:]
            for (key, value) in dreams where key.count <= 48 {
                if let at = value.numberValue(coercingStrings: false, finiteOnly: false) { restored[key] = Date(timeIntervalSince1970: at) }
            }
            Self.boundDateLedger(&restored)
            capsulePresentationState.dreamThemeSurfaced = restored
        }
    }

    static func presentationCommitIdentity(
        _ state: CognitiveCapsulePresentationState
    ) -> CognitiveCapsulePresentationState {
        var masked = state
        masked.lastSoundEchoNodeIds = []
        masked.soundRutTurnsSinceSurfaced = 0
        masked.remindedOfTurnsSinceSurfaced = 0
        masked.fingerprintFamily = nil
        masked.feltShown = nil
        masked.feltHistory = [:]
        return masked
    }

    private struct CapsuleLineFit {
        enum Delivery { case whole, clipped }

        let text: String
        let truncated: Bool
        let deliveries: [String: Delivery]

        func delivered(_ line: String) -> Bool { deliveries[line] == .whole }
    }

    private func fitCapsuleLines(_ lines: [String], maxCharacters: Int) -> CapsuleLineFit {
        var kept: [String] = []
        var deliveries: [String: CapsuleLineFit.Delivery] = [:]
        var used = 0
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let separatorCost = kept.isEmpty ? 0 : 1
            if used + separatorCost + line.count <= maxCharacters {
                kept.append(line)
                deliveries[rawLine] = .whole
                used += separatorCost + line.count
                continue
            }

            let available = maxCharacters - used - separatorCost
            if available >= 24, !line.hasPrefix("- Sound:") {
                let clipped = capsuleLineText(line, maxCharacters: available)
                if !clipped.isEmpty {
                    kept.append(clipped)
                    deliveries[rawLine] = deliveries[rawLine] ?? .clipped
                }
            }
            return CapsuleLineFit(text: kept.joined(separator: "\n"), truncated: true, deliveries: deliveries)
        }
        return CapsuleLineFit(text: kept.joined(separator: "\n"), truncated: false, deliveries: deliveries)
    }

    func capsuleLineText(_ text: String, maxCharacters: Int) -> String {
        let normalized = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard maxCharacters >= 0, normalized.count > maxCharacters else { return normalized }

        if let sentence = firstCompleteSentence(in: normalized, maxCharacters: maxCharacters),
           sentence.count >= min(48, maxCharacters) {
            return sentence
        }

        let suffix = "..."
        let prefixLimit = max(0, maxCharacters - suffix.count)
        guard prefixLimit > 0 else {
            return TextClipping.prefixOrWhole(normalized, maxCharacters: maxCharacters)
        }
        let prefix = String(normalized.prefix(prefixLimit))
        if let breakIndex = prefix.lastIndex(where: { $0 == " " || $0 == "," || $0 == ";" || $0 == ":" }) {
            let candidate = String(prefix[..<breakIndex])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.count >= min(48, prefixLimit) {
                return candidate + suffix
            }
        }
        return prefix + suffix
    }

    private func firstCompleteSentence(in text: String, maxCharacters: Int) -> String? {
        guard maxCharacters > 0, !text.isEmpty else { return nil }
        let limit = text.index(text.startIndex, offsetBy: min(maxCharacters, text.count))
        var index = text.startIndex
        var end: String.Index?
        while index < limit {
            let character = text[index]
            if character == "." || character == "!" || character == "?" {
                end = text.index(after: index)
            }
            index = text.index(after: index)
        }
        guard let end else { return nil }
        let sentence = String(text[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        return sentence.isEmpty ? nil : sentence
    }
}
