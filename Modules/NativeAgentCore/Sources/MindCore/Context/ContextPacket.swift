import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ContextPacket.swift` | Context packet, expandable pointers, safe representation leads, the matched passage of a long memory, the memory an item is close to and retained memory roots |
public struct ContextAtomPointer: Codable, Equatable, Sendable {
    public let atomID: ContextAtomID
    public let sourceID: ContextSourceID
    public let sourceHash: String
    public let generationID: Int64
    public let kind: ContextAtomKind
    public let headingPath: [String]
    public let sourceRange: ContextSourceRange
    public let scent: String?

    package var lazyLine: String {
        let base = "- \(atomID.rawValue): " + (headingPath.isEmpty ? kind.rawValue : headingPath.joined(separator: " > "))
        guard let scent, !scent.isEmpty else { return base }
        return "\(base) — \(scent)"
    }

    public init(atom: ContextStoredAtom, generationID: Int64, scent: String? = nil) {
        atomID = atom.draft.id
        sourceID = atom.draft.sourceID
        sourceHash = atom.draft.sourceHash
        self.generationID = generationID
        kind = atom.draft.kind
        headingPath = atom.draft.headingPath
        sourceRange = atom.draft.sourceRange
        self.scent = scent
    }
}
public enum ContextPacketRepresentation: String, Codable, Sendable {
    case body
    case deterministicSummary = "deterministic_summary"
    case passage
}
public struct ContextPacketItem: Codable, Equatable, Sendable {
    public let pointer: ContextAtomPointer
    public let text: String
    public let representation: ContextPacketRepresentation
    public let mandatory: Bool
    public let characterCount: Int
    public let summary: String?
    public let recordedAt: Date?
    public let roots: [MemoryRoot]?
    public let untrustedSources: [String]?
    public internal(set) var closeTo: ContextAtomID?
    public internal(set) var moreLikeIt: Int?

    public init(
        pointer: ContextAtomPointer,
        text: String,
        representation: ContextPacketRepresentation,
        mandatory: Bool,
        summary: String? = nil,
        recordedAt: Date? = nil,
        roots: [MemoryRoot]? = nil,
        untrustedSources: [String]? = nil
    ) {
        self.pointer = pointer
        self.text = text
        self.representation = representation
        self.mandatory = mandatory
        self.characterCount = text.count
        let trimmedSummary = summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.summary = (trimmedSummary?.isEmpty == false) ? trimmedSummary : nil
        self.recordedAt = recordedAt
        self.roots = roots
        self.untrustedSources = untrustedSources
    }
    public init(
        atom: ContextStoredAtom,
        generationID: Int64,
        text: String,
        representation: ContextPacketRepresentation,
        mandatory: Bool
    ) {
        self.init(
            pointer: ContextAtomPointer(atom: atom, generationID: generationID),
            text: text,
            representation: representation,
            mandatory: mandatory,
            summary: atom.draft.deterministicSummary,
            recordedAt: ContextMemoryLead.recordedAt(for: atom.draft),
            roots: ContextMemoryLead.roots(for: atom.draft),
            untrustedSources: ContextMemoryLead.untrustedSources(for: atom.draft)
        )
    }
}
extension ContextPacketItem {
    public func isExpandable(thresholdChars: Int) -> Bool {
        representation != .body || expansionLead(thresholdChars: thresholdChars) != nil
    }
    public func expansionLead(thresholdChars: Int) -> String? {
        guard thresholdChars > 0, text.count > thresholdChars else { return nil }
        let summary = self.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = summary.flatMap { $0.isEmpty ? nil : $0 } ?? text
        let lead = pointer.kind == .memory || pointer.kind == .correction
            ? source : Self.firstSentences(of: source)
        return lead.count < text.count ? lead : nil
    }
    private static func firstSentences(of text: String) -> String {
        let limit = 240
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        let window = String(trimmed.prefix(limit))

        var lastSentenceBoundary: String.Index?
        var lastSafeWhitespace: String.Index?
        var insideCodeSpan = false
        var tokenStart = window.startIndex
        var index = window.startIndex
        while index < window.endIndex {
            let character = window[index]
            let next = window.index(after: index)
            if character == "`" {
                insideCodeSpan.toggle()
            } else if character.isWhitespace {
                if !insideCodeSpan { lastSafeWhitespace = index }
                tokenStart = next
            } else if character == "." || character == "!" || character == "?" {
                let endsToken = next == window.endIndex || window[next].isWhitespace
                let tokenIsURL = window[tokenStart..<next].contains("://")
                if endsToken, !insideCodeSpan, !tokenIsURL {
                    lastSentenceBoundary = next
                }
            }
            index = next
        }
        if let lastSentenceBoundary {
            let sentence = String(window[window.startIndex..<lastSentenceBoundary])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { return sentence }
        }
        if let lastSafeWhitespace {
            let words = String(window[window.startIndex..<lastSafeWhitespace])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { return words }
        }
        return ""
    }
}
public struct ContextPacket: Codable, Equatable, Sendable {
    public let generationID: Int64
    public let sourceFingerprint: String
    public let selectedItems: [ContextPacketItem]
    public let expandablePointers: [ContextAtomPointer]
    public let degradedSources: [ContextDegradedSourceNotice]
    public let budget: ContextBudgetUsage
    public let receipt: ContextSelectionReceipt
    package var associationWalkMicroseconds: Int?

    private enum CodingKeys: String, CodingKey {
        case generationID, sourceFingerprint, selectedItems, expandablePointers, degradedSources, budget, receipt
    }

    public var characterCount: Int { budget.usedCharacters }

    static func survivors(_ items: [ContextPacketItem], excluding ids: Set<ContextAtomID>) -> [ContextPacketItem] {
        var leads: [ContextAtomID: ContextAtomID] = [:]
        var kept: [ContextPacketItem] = []
        for var item in items where !ids.contains(item.pointer.atomID) {
            let group = item.closeTo ?? item.pointer.atomID
            item.closeTo = leads[group]
            if item.closeTo == nil { leads[group] = item.pointer.atomID }
            kept.append(item)
        }
        return kept
    }

    static func associationCost(_ pointer: ContextAtomPointer, first: Bool) -> Int {
        pointer.lazyLine.count + (first ? "\n\n# Deeper context\n".count : 1)
    }

    public var associationPointers: [ContextAtomPointer] {
        let ids = Set(receipt.memoryRecall.compactMap { $0.associationSeed == nil ? nil : $0.atomID })
        return expandablePointers.filter { ids.contains($0.atomID) }
    }
}
