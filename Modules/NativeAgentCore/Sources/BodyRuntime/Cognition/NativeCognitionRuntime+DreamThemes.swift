import Synchronization
import SenseCore
import MindCore
import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import os
// Blueprint: | `NativeCognitionRuntime+DreamThemes.swift` | Read cached dream themes and extract bounded themes |

extension NativeCognitionRuntime {

    struct DreamThemeFile: Codable, Equatable, Sendable {
        var diary: String
        var stamp: Double
        var root: String?
        var epoch: MemoryEmbeddingEpoch?
        var phrases: [Phrase]
        struct Phrase: Codable, Equatable, Sendable {
            var id: String
            var text: String
            var vector: [Float]
        }
    }

    nonisolated static let dreamThemeLife: TimeInterval = 60 * 3_600
    nonisolated static let dreamThemeMaxPhrases = 5
    nonisolated static let dreamThemeScoreFloor = 0.62

    private nonisolated static func savedDreamTheme(_ dataRoot: URL) -> Kept<DreamThemeFile?> {
        .at(dataRoot.appendingPathComponent("cognition/dream_themes.json"), empty: nil, form: .json())
    }

    nonisolated static func dreamThemes(
        message: String,
        excluding: Set<String>,
        dataRoot: URL,
        now: Date,
        isWarm: @Sendable () async -> Bool,
        embeddingEpoch: @Sendable () async throws -> MemoryEmbeddingEpoch?,
        embed: @escaping @Sendable ([String]) async throws -> MemoryEmbeddingBatch,
        embedQuery: @Sendable ([String]) async throws -> MemoryEmbeddingBatch
    ) async -> CognitiveCueRead<[CognitiveDreamTheme]> {
        let diary: LivingDiary?
        do { diary = try await livingDiary(dataRoot: dataRoot, now: now) } catch {
            return CognitiveCueRead([], unreadable: ["last night's dream diary (\(error.localizedDescription))"])
        }
        guard let diary else { return CognitiveCueRead([]) }
        let epoch: MemoryEmbeddingEpoch
        do {
            guard let available = try await embeddingEpoch(), await isWarm() else { return CognitiveCueRead([]) }
            epoch = available
        } catch {
            return CognitiveCueRead([], unreadable: ["the dream embedding epoch (\(error.localizedDescription))"])
        }
        let space = DreamThemeSpace(root: dataRoot.standardizedFileURL.resolvingSymlinksInPath().path, epoch: epoch)
        let cached: DreamThemeFile?
        do { cached = try cachedDreamTheme(dataRoot: dataRoot, diary: diary, space: space) } catch {
            requestDreamThemeExtraction(dataRoot: dataRoot, diary: diary, space: space, embed: embed)
            return CognitiveCueRead([], unreadable: ["the dream theme cache (\(error.localizedDescription)); " + dreamThemeExtractionStatus(
                diary: diary, space: space)])
        }
        if let cached, cached.phrases.allSatisfy({ excluding.contains($0.id) }) { return CognitiveCueRead([]) }
        guard let file = cached else {
            requestDreamThemeExtraction(dataRoot: dataRoot, diary: diary, space: space, embed: embed)
            return CognitiveCueRead([], unreadable: [dreamThemeExtractionStatus(diary: diary, space: space)])
        }
        let query: [Float]
        do { query = try await messageVector(message, space: space, embed: embedQuery) } catch {
            return CognitiveCueRead([], unreadable: ["this message's meaning for the dream cue (\(error.localizedDescription))"])
        }
        guard !file.phrases.contains(where: { $0.vector.count != query.count }) else {
            requestDreamThemeExtraction(dataRoot: dataRoot, diary: diary, space: space, embed: embed)
            return CognitiveCueRead([], unreadable: [dreamThemeExtractionStatus(diary: diary, space: space)])
        }
        let comparison = VectorMath.CosineQuery(query)
        return CognitiveCueRead(file.phrases
            .filter { !excluding.contains($0.id) }
            .map { CognitiveDreamTheme(id: $0.id, text: $0.text, score: comparison.score($0.vector)) }
            .filter { $0.score >= dreamThemeScoreFloor }
            .sorted { $0.score > $1.score })
    }

    struct DreamThemeSpace: Hashable, Sendable {
        let root: String
        let epoch: MemoryEmbeddingEpoch
    }
    private static let lastMessageVector = Mutex<(space: DreamThemeSpace, message: String, vector: [Float])?>(nil)

    nonisolated static func messageVector(
        _ message: String,
        space: DreamThemeSpace,
        embed: @Sendable ([String]) async throws -> MemoryEmbeddingBatch
    ) async throws -> [Float] {
        if let hit = lastMessageVector.withLock({ $0 }), hit.space == space, hit.message == message { return hit.vector }
        let batch = try await embed([message])
        guard batch.epoch == space.epoch, let vector = batch.vectors.first, !vector.isEmpty else {
            throw CocoaError(.coderInvalidValue)
        }
        lastMessageVector.withLock { $0 = (space, message, vector) }
        return vector
    }

    struct LivingDiary: Sendable {
        let name: String
        let text: String
        let written: Date
    }

    nonisolated static func livingDiary(dataRoot: URL, now: Date) async throws -> LivingDiary? {
        guard let newest = try await DreamDiary(dataRoot: dataRoot).newestNightly() else { return nil }
        guard let written = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(newest.changedAt) else {
            throw PersistenceCoreError.ioFailure("The dream \(newest.name) holds a change time that cannot be read.")
        }
        guard now.timeIntervalSince(written) < dreamThemeLife else { return nil }
        return LivingDiary(name: newest.name, text: newest.text, written: written)
    }

    nonisolated static func cachedDreamTheme(dataRoot: URL, diary: LivingDiary, space: DreamThemeSpace) throws -> DreamThemeFile? {
        guard let cached = try savedDreamTheme(dataRoot).read(),
              cached.diary == diary.name, cached.stamp == diary.written.timeIntervalSince1970,
              cached.root == space.root, cached.epoch == space.epoch else { return nil }
        return cached
    }

    private struct DreamThemeExtractionState: Sendable {
        let diary: String
        let stamp: Double
        let space: DreamThemeSpace
        var failure: String?
        var running: Bool
        var task: Task<Void, Never>?
        func matches(_ diary: LivingDiary, _ space: DreamThemeSpace) -> Bool {
            self.diary == diary.name && stamp == diary.written.timeIntervalSince1970 && self.space == space
        }
    }
    private static let dreamThemeExtractions = Mutex<[String: DreamThemeExtractionState]>([:])

    nonisolated static func joinPendingDreamThemeExtractions() async {
        while true {
            let pending = dreamThemeExtractions.withLock { states in
                states.values.compactMap(\.task)
            }
            guard !pending.isEmpty else { return }
            for task in pending { await task.value }
        }
    }

    nonisolated static func dreamThemeExtractionStatus(diary: LivingDiary, space: DreamThemeSpace) -> String {
        let state = dreamThemeExtractions.withLock { $0[space.root] }
        if let state, state.matches(diary, space), let failure = state.failure {
            return "dream theme extraction unavailable: " + failure + "; the next turn that looks for it reads it again"
        }
        return "dream theme extraction is still being read; no residue is claimed for this turn"
    }

    nonisolated static func requestDreamThemeExtraction(
        dataRoot: URL,
        diary: LivingDiary,
        space: DreamThemeSpace,
        embed: @escaping @Sendable ([String]) async throws -> MemoryEmbeddingBatch
    ) {
        dreamThemeExtractions.withLock { states in
            let last = states[space.root]
            guard last?.running != true else { return }
            let task = Task.detached(priority: .utility) {
                do {
                    _ = try await extractDreamTheme(dataRoot: dataRoot, diary: diary, space: space, embed: embed)
                    dreamThemeExtractions.withLock { $0[space.root] = nil }
                } catch {
                    let cause = error.localizedDescription
                    nativeLog("cognition: the themes of dream_diary/%@.md were not read: %@", diary.name, cause)
                    dreamThemeExtractions.withLock { states in
                        states[space.root]?.running = false
                        states[space.root]?.failure = cause
                        states[space.root]?.task = nil
                    }
                }
            }
            states[space.root] = DreamThemeExtractionState(diary: diary.name,
                stamp: diary.written.timeIntervalSince1970, space: space,
                failure: last?.matches(diary, space) == true ? last?.failure : nil, running: true, task: task)
        }
    }

    nonisolated static func extractDreamTheme(
        dataRoot: URL,
        diary: LivingDiary,
        space: DreamThemeSpace,
        embed: @Sendable ([String]) async throws -> MemoryEmbeddingBatch
    ) async throws -> DreamThemeFile {
        let (candidates, gist) = dreamThemeCandidates(diary.text)
        let vectors: [[Float]]
        let kept: [Int]
        if candidates.isEmpty || gist.isEmpty {
            vectors = []
            kept = []
        } else {
            let batch = try await embed(candidates + [gist])
            guard batch.epoch == space.epoch, batch.vectors.count == candidates.count + 1 else {
                throw PersistenceCoreError.ioFailure("Dream theme embedding epoch or vector count changed during extraction.")
            }
            vectors = batch.vectors
            if candidates.count <= dreamThemeMaxPhrases {
                kept = Array(candidates.indices)
            } else {
                let center = VectorMath.CosineQuery(vectors[candidates.count])
                let scores = candidates.indices.map { center.score(vectors[$0]) }
                kept = candidates.indices.sorted { scores[$0] > scores[$1] }.prefix(dreamThemeMaxPhrases).sorted()
            }
        }
        let file = DreamThemeFile(
            diary: diary.name,
            stamp: diary.written.timeIntervalSince1970,
            root: space.root, epoch: space.epoch,
            phrases: kept.map { .init(id: "\(diary.name)#\($0 + 1)", text: candidates[$0], vector: vectors[$0]) })
        let current = try await livingDiary(dataRoot: dataRoot, now: diary.written)
        guard current?.name == diary.name, current?.written == diary.written else {
            throw PersistenceCoreError.ioFailure("Dream diary changed before its theme cache committed.")
        }
        try savedDreamTheme(dataRoot).edit(.startOver) { $0 = file }
        return file
    }

    nonisolated static func dreamThemeCandidates(_ markdown: String) -> (phrases: [String], gist: String) {
        var themes: [String] = []
        var gist: [String] = []
        var inThemes = false
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("**Emerging themes") { inThemes = true; continue }
            if inThemes {
                if line.hasPrefix("- ") { themes.append(String(line.dropFirst(2))); continue }
                if line.isEmpty { continue }
                inThemes = false
            }
            if line.hasPrefix("**"), line.hasSuffix("**"), !line.hasSuffix(":**") {
                gist.append(String(line.dropFirst(2).dropLast(2)))
            } else if line.hasPrefix("_Mood:") {
                gist.append(line.trimmingCharacters(in: CharacterSet(charactersIn: "_")))
            } else if !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("_"), !line.hasPrefix("**"),
                      !line.hasPrefix("- "), gist.count < 3 {
                gist.append(line)
            }
        }
        let text = gist.joined(separator: " ")
        return (themes.map { PartFace.oneLine($0, limit: 160) }.filter { $0.count >= 8 }, PartFace.oneLine(text, limit: 2_000))
    }

}
