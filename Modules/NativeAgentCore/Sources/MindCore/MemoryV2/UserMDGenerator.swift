import Darwin
import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `UserMDGenerator.swift` | Render eligible pinned facts into the bounded generated section of the USER document held in mind and preserve the rest of it |

public enum UserMDGeneratorError: Error, CustomStringConvertible, LocalizedError {
    case onboardingIncomplete
    case damagedExistingDocument(String)

    public var failure: ToolFailureError {
        switch self {
        case .onboardingIncomplete:
            return ToolFailureError("The USER document's generated section requires completed setup.", effects: .none,
                owner: "Setup", tap: "Setup", personDecides: true,
                code: "user_projection_setup_required", status: .refused,
                instruction: "Complete setup before regenerating the USER document.")
        case .damagedExistingDocument(let reason):
            return ToolFailureError("The USER document held in mind is damaged: \(reason)", effects: .none, owner: "USER",
                nextCall: ToolFailureError.call("app", ["action": .string("persona.read"), "args": .object(["kind": .string("user")])]),
                code: "user_projection_document_damaged", status: .refused,
                instruction: "Read USER and repair its section markers while preserving all authored text.")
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
    private let nowProvider: @Sendable () -> Date
    private var pending = false
    private var pendingTask: Task<Void, Never>?
    private var stopped = false
    private var shutdownTask: Task<Void, Never>?

    public init(
        storage: MemoryStorage,
        dataRoot: URL,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.storage = storage
        self.dataRoot = dataRoot
        self.nowProvider = now
    }

    public nonisolated var onboardingHasCompleted: Bool {
        NativeAgentPublicSafety.hasCompletedOnboarding(dataRoot: dataRoot)
    }

    public func requestRegeneration() async throws {
        guard !stopped else { throw CancellationError() }
        guard onboardingHasCompleted else {
            throw UserMDGeneratorError.onboardingIncomplete
        }
        pending = true
        if pendingTask == nil {
            pendingTask = Task {
                await flushPending()
                pendingTask = nil
            }
        }
    }

    private func flushPending() async {
        while pending {
            pending = false
            do {
                try await regenerateDocument()
            } catch {
                nativeLog("UserMDGenerator: regeneration failed: %@", String(describing: error))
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

    public func regenerate() async throws {
        guard !stopped else { throw CancellationError() }
        try await regenerateDocument()
    }

    private func regenerateDocument() async throws {
        let manifestPath = dataRoot.appendingPathComponent(NativeAgentPublicSafety.completionIntentPath)
        do {
            try await DurableFiles.withFileLock(manifestPath) { [storage, nowProvider, dataRoot] in
                guard try NativeAgentPublicSafety.checkedOnboardingCompletion(dataRoot: dataRoot) else {
                    throw UserMDGeneratorError.onboardingIncomplete
                }
                let pins = try await storage.userDocumentPins(persona: MemoryV2Defaults.personaID)
                let body = Self.renderBody(dataRoot: storage.dataRoot, pinned: pins, now: nowProvider())
                let mind = try await MemoryStore.selfStorage(dataRoot: storage.dataRoot)
                let genesis: String?
                if try await mind.selfText(document: "USER") == nil {
                    genesis = try await PersonaEngine(root: PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot), dataRoot: dataRoot)
                        .genesisDocument(id: "USER")
                } else {
                    genesis = nil
                }
                try await mind.changeSelf(document: "USER", by: .memory, reason: "user_regenerated") { current in
                    try Self.replacingGeneratedBody(body, in: current ?? genesis ?? "")
                }
            }
            RepairOwed.settle(dataRoot, operation: "memory.user_projection", evidence: .init(source: "memory", id: MemoryV2Defaults.personaID))
        } catch {
            if error is CancellationError { throw error }
            RepairOwed.owe(dataRoot, id: "user-projection:" + UUID().uuidString, kind: .act, operation: "memory.user_projection",
                owner: "USER", words: "Regenerating the USER document failed: \(error)")
            throw error
        }
    }

    private static func renderBody(dataRoot: URL, pinned: [StoredMemory], now: Date) -> String {
        var budget = UserMDAutogenMarkers.promptByteCap - "# USER\n".utf8.count
        var lines: [String] = []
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
            guard let content = Self.userFactText(m, now: now) else { return nil }
            return MemoryDataProvenance.presentation(
                MemorySenseProvenance.presentation(content, metadata: m.metadata), metadata: m.metadata, trust: trust)
        }
    }

    static func userFactText(_ memory: StoredMemory, now: Date) -> String? {
        guard let kind = MemoryRecallScoring.kind(of: memory.metadata), userIdentityKinds.contains(kind),
              MemoryLifecycle.isRecallEligible(memory.lifecycle),
              MemoryRecallScoring.hasStarted(validFrom: memory.validFrom, at: now),
              MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: memory.validTo, at: now),
              !MemoryStorage.metadataFlag(memory.metadata, MemoryStorage.pendingAdmissionKey),
              MemoryCandidateQuality.isDurableCandidate(text: memory.content) else { return nil }
        let content = MemoryTextClip.memoryDisplayText(memory.content.replacingOccurrences(of: "\n", with: " "), kind: kind)
        return content.isEmpty ? nil : content
    }

    static let userIdentityKinds: Set<String> = MemoryKindStamp.personKinds

    public static func pinFailure(kind: String?) -> ToolFailureError? {
        if userIdentityKinds.contains(kind ?? "") { return nil }
        return ToolFailureError("Pins carry facts about the user; \(kind ?? "a memory with no kind") is excluded.", effects: .none,
            nextCall: ToolFailureError.call("app", ["action": .string("memory.list")]),
            code: "memory_pin_kind_excluded", status: .refused,
            instruction: "Leave it unpinned; read saved memories with memory.list.", recovery: .inspect)
    }


    private static func replacingGeneratedBody(_ body: String, in document: String) throws -> String {
        let generated = "\(bodyStartMarker)\n\(body)\(body.hasSuffix("\n") ? "" : "\n")\(bodyEndMarker)"
        var document = document
        if let range = try documentLayout(document).generatedBody {
            document.replaceSubrange(range, with: generated)
        } else {
            if !document.isEmpty && !document.hasSuffix("\n") { document += "\n" }
            document += generated + "\n"
        }
        return document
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

    nonisolated static func arrived(_ document: String) -> String {
        guard (try? documentLayout(document)) == nil else { return document }
        let marks = [preambleStartMarker, preambleEndMarker, bodyStartMarker, bodyEndMarker]
        let byteOrder = document.first == "\u{FEFF}" ? "\u{FEFF}" : ""
        var kept = byteOrder
        var line = ""
        func take() {
            var words = Substring(line)
            if words.last == "\n" || words.last == "\r\n" { words.removeLast() }
            if words.last == "\r" { words.removeLast() }
            if words.first == "\u{FEFF}" { words.removeFirst() }
            if !marks.contains(String(words)) { kept += line }
            line = ""
        }
        for character in document.dropFirst(byteOrder.count) {
            line.append(character)
            if character == "\n" || character == "\r\n" { take() }
        }
        take()
        return kept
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
