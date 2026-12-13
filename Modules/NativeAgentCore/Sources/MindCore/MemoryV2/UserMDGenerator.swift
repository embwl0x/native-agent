import Darwin
import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `UserMDGenerator.swift` | `UserMDGenerator`, `MemoryKindStamp.personKinds`, `UserMDAutogenMarkers.promptByteCap` |

public enum UserMDGeneratorError: Error, CustomStringConvertible, LocalizedError {
    case onboardingIncomplete
    case damagedExistingDocument(String)

    public var failure: ToolFailureError {
        switch self {
        case .onboardingIncomplete:
            return ToolFailureError("USER.md generation requires completed setup.", effects: .none,
                owner: "Setup", tap: "Setup", personDecides: true,
                code: "user_projection_setup_required", status: .refused,
                instruction: "Complete setup before generating USER.md.")
        case .damagedExistingDocument(let reason):
            return ToolFailureError("Existing USER.md is damaged: \(reason)", effects: .none, owner: "USER.md",
                nextCall: ToolFailureError.call("app", ["action": .string("persona.read"), "args": .object(["kind": .string("user")])]),
                code: "user_projection_document_damaged", status: .refused,
                instruction: "Inspect USER.md and repair its encoding or section markers while preserving all authored text.")
        }
    }

    public var description: String { MemoryV2Error.describe(failure) }
    public var errorDescription: String? { description }
}

public actor UserMDGenerator {
    public static let preambleStartMarker = UserMDAutogenMarkers.preambleStart
    public static let preambleEndMarker = UserMDAutogenMarkers.preambleEnd
    public static let bodyStartMarker = UserMDAutogenMarkers.bodyStart
    public static let bodyEndMarker = UserMDAutogenMarkers.bodyEnd

    private let storage: MemoryStorage
    private let dataRoot: URL
    private let personaRoot: URL?
    private let nowProvider: @Sendable () -> Date
    private var pendingPersonas: Set<String> = []
    private var pendingTask: Task<Void, Never>?
    private var stopped = false
    private var shutdownTask: Task<Void, Never>?

    public init(
        storage: MemoryStorage,
        dataRoot: URL,
        personaRoot: URL? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.storage = storage
        self.dataRoot = dataRoot
        self.personaRoot = personaRoot
        self.nowProvider = now
    }

    public nonisolated var onboardingHasCompleted: Bool {
        NativeAgentPublicSafety.hasCompletedOnboarding(dataRoot: dataRoot)
    }

    public nonisolated func userMDPath(persona: String) -> URL {
        if let personaRoot {
            return personaRoot.appendingPathComponent("USER.md")
        }
        return dataRoot
            .appendingPathComponent("persona", isDirectory: true)
            .appendingPathComponent(persona, isDirectory: true)
            .appendingPathComponent("USER.md")
    }

    public func requestRegeneration(persona: String = MemoryV2Defaults.personaID) async throws {
        guard !stopped else { throw CancellationError() }
        guard onboardingHasCompleted else {
            throw UserMDGeneratorError.onboardingIncomplete
        }
        let projectionPersona = projectionPersona(for: persona)
        pendingPersonas.insert(projectionPersona)
        if pendingTask == nil {
            pendingTask = Task {
                await flushPending()
                pendingTask = nil
            }
        }
    }

    private func projectionPersona(for requestedPersona: String) -> String {
        guard personaRoot != nil else { return requestedPersona }
        return MemoryV2Defaults.personaID
    }

    private func flushPending() async {
        while !pendingPersonas.isEmpty {
            let personas = pendingPersonas
            pendingPersonas.removeAll()
            for persona in personas {
                do {
                    _ = try await regenerateDocument(persona: persona)
                } catch {
                    nativeLog("UserMDGenerator: regeneration failed for %@: %@", persona, String(describing: error))
                }
            }
        }
    }

    public func shutdown() async {
        if let shutdownTask { await shutdownTask.value; return }
        guard !stopped else { return }
        stopped = true
        let trailing = pendingTask
        let drain = Task {
            await trailing?.value
            await flushPending()
        }
        shutdownTask = drain
        await drain.value
        shutdownTask = nil
    }

    @discardableResult
    public func regenerate(persona: String = MemoryV2Defaults.personaID) async throws -> URL {
        guard !stopped else { throw CancellationError() }
        return try await regenerateDocument(persona: persona)
    }

    private func regenerateDocument(persona: String) async throws -> URL {
        let projectionPersona = projectionPersona(for: persona)
        let target = userMDPath(persona: projectionPersona)
        let parent = target.deletingLastPathComponent()

        let manifestPath = dataRoot.appendingPathComponent(NativeAgentPublicSafety.completionIntentPath)
        do {
            try await DurableFiles.withFileLock(manifestPath) { [self, storage, nowProvider, target] in
                guard try NativeAgentPublicSafety.checkedOnboardingCompletion(dataRoot: dataRoot) else {
                    throw UserMDGeneratorError.onboardingIncomplete
                }
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                return try await DurableFiles.withFileLock(target) {
                    let memories = try await storage.listMemories(
                        persona: projectionPersona, status: "active", limit: nil
                    )
                    let now = nowProvider()
                    let body = Self.renderBody(dataRoot: storage.dataRoot, memories: memories, now: now)
                    try Self.replaceGeneratedBody(body, at: target)
                }
            }
            RepairOwed.settle(dataRoot, operation: "memory.user_projection", evidence: .init(source: "memory", id: projectionPersona))
            return target
        } catch {
            if error is CancellationError { throw error }
            RepairOwed.owe(dataRoot, id: "user-projection:" + UUID().uuidString, kind: .act, operation: "memory.user_projection",
                owner: target.path, words: "USER.md regeneration failed: \(error)")
            throw error
        }
    }

    package static func atomicReplaceIfChanged(_ payload: String, existingBytes: Data?, at target: URL) throws {
        let bytes = Data(payload.utf8)
        if existingBytes == bytes { return }
        try DurableFiles.writeDataAtomicDurable(bytes, to: target)
    }


    static func renderBody(dataRoot: URL, memories: [StoredMemory], now: Date) -> String {
        var budget = UserMDAutogenMarkers.promptByteCap - "# USER\n".utf8.count
        var lines: [String] = []
        let pinned = memories.filter { MemoryStorage.metadataFlag($0.metadata, "pinned") }
        for fact in userFacts(dataRoot: dataRoot, memories: pinned, now: now) {
            let singleLine = fact.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: " ")
            let line = "- \(singleLine)\n"
            guard line.utf8.count <= budget else { continue }
            lines.append(line)
            budget -= line.utf8.count
        }
        return "# User Facts (auto-generated from memory SQLite)\n\n" + lines.joined() + "\n"
    }

    static func userFacts(dataRoot: URL, memories: [StoredMemory], now: Date = Date()) -> some Sequence<String> {
        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, memories.map(\.metadata))
        return memories.lazy.compactMap { m -> String? in
            guard let kind = MemoryRecallScoring.kind(of: m.metadata),
                  Self.userIdentityKinds.contains(kind) else { return nil }
            guard MemoryLifecycle.isRecallEligible(m.lifecycle) else { return nil }
            guard MemoryRecallScoring.hasStarted(validFrom: m.validFrom, at: now) else { return nil }
            guard MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: m.validTo, at: now) else { return nil }
            guard !MemoryStorage.metadataFlag(m.metadata, MemoryStorage.pendingAdmissionKey) else { return nil }
            guard MemoryCandidateQuality.isDurableCandidate(text: m.content) else { return nil }
            let content = MemoryTextClip.memoryDisplayText(
                m.content.replacingOccurrences(of: "\n", with: " "),
                kind: MemoryRecallScoring.kind(of: m.metadata)
            )
            guard !content.isEmpty else { return nil }
            return MemoryDataProvenance.presentation(
                MemorySenseProvenance.presentation(content, metadata: m.metadata), metadata: m.metadata, trust: trust)
        }
    }

    static let userIdentityKinds: Set<String> = MemoryKindStamp.personKinds

    public static func pinFailure(kind: String?) -> ToolFailureError? {
        if userIdentityKinds.contains(kind ?? "") { return nil }
        return ToolFailureError("Pins carry facts about the user; \(kind ?? "a memory with no kind") is excluded.", effects: .none,
            nextCall: ToolFailureError.call("app", ["action": .string("memory.list")]),
            code: "memory_pin_kind_excluded", status: .refused,
            instruction: "Leave it unpinned; read saved memories with memory.list.", recovery: .inspect)
    }


    private static func replaceGeneratedBody(_ body: String, at url: URL) throws {
        let generated = "\(bodyStartMarker)\n\(body)\(body.hasSuffix("\n") ? "" : "\n")\(bodyEndMarker)"
        let bytes: Data
        do {
            bytes = try Data(contentsOf: url)
        } catch let error as CocoaError where error.isFileAbsent {
            try atomicReplaceIfChanged(generated + "\n", existingBytes: nil, at: url)
            return
        } catch {
            throw UserMDGeneratorError.damagedExistingDocument("unreadable: \(error)")
        }
        guard var document = String(validating: bytes, as: UTF8.self) else {
            throw UserMDGeneratorError.damagedExistingDocument("not valid UTF-8")
        }
        let layout = try documentLayout(document)
        if let range = layout.generatedBody {
            document.replaceSubrange(range, with: generated)
        } else {
            if !document.isEmpty && !document.hasSuffix("\n") { document += "\n" }
            document += generated + "\n"
        }
        try atomicReplaceIfChanged(document, existingBytes: bytes, at: url)
    }

    nonisolated static func documentLayout(_ document: String) throws -> (generatedBody: Range<String.Index>?, authored: Bool) {
        let lineBreak: (Character) -> Bool = { $0 == "\n" || $0 == "\r\n" }
        let contents = document.first == "\u{FEFF}" ? document.dropFirst() : document[...]
        let lines = contents.split(whereSeparator: lineBreak)
        let body = try section(in: lines, start: bodyStartMarker, end: bodyEndMarker)
        let preamble = try section(in: lines, start: preambleStartMarker, end: preambleEndMarker)
        guard let body else { return (nil, true) }
        if let preamble, body.overlaps(preamble) {
            throw UserMDGeneratorError.damagedExistingDocument("the preamble overlaps the generated body")
        }
        let authored = lines.contains { line in
            !body.contains(line.startIndex) && line != preambleStartMarker && line != preambleEndMarker
                && !line.allSatisfy(\.isWhitespace)
        }
        return (body, authored)
    }

    private nonisolated static func section(in lines: [Substring], start: String, end: String) throws -> Range<String.Index>? {
        let starts = lines.filter { $0 == start }
        let ends = lines.filter { $0 == end }
        if starts.isEmpty && ends.isEmpty { return nil }
        guard starts.count == 1, ends.count == 1, let opening = starts.first, let closing = ends.first,
              opening.endIndex <= closing.startIndex else {
            throw UserMDGeneratorError.damagedExistingDocument("section markers are missing, duplicated, or out of order")
        }
        return opening.startIndex..<closing.endIndex
    }
}

extension UserMDGenerator {
    public func regenerate() async throws -> URL {
        try await self.regenerate(persona: MemoryV2Defaults.personaID)
    }
}
