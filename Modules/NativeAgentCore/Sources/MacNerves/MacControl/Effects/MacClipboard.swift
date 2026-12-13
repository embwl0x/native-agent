import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
import UniformTypeIdentifiers

import AppKit

// Blueprint: | `MacClipboard.swift` | Permission-bound pasteboard reads and writes, bounded redacted text and metadata-only copy observations |


public struct MacPasteboardType: Sendable, Equatable {
    public let identifier: String
    public let bytes: Int?

    public init(identifier: String, bytes: Int? = nil) {
        self.identifier = identifier
        self.bytes = bytes
    }
}

public struct MacPasteboardContents: Sendable, Equatable {
    public let text: String?
    public let concealed: Bool
    public let types: [MacPasteboardType]
    public let changeCount: Int

    public init(text: String?, concealed: Bool, types: [MacPasteboardType], changeCount: Int) {
        self.text = text
        self.concealed = concealed
        self.types = types
        self.changeCount = changeCount
    }
}

public protocol MacPasteboardSource: Sendable {
    func read() -> MacPasteboardContents?
    @MainActor func write(text: String) -> Bool
}

public struct SystemMacPasteboardSource: MacPasteboardSource {
    public init() {}

    public func read() -> MacPasteboardContents? {
        let board = NSPasteboard.general
        let changeCount = board.changeCount
        let boardTypes = board.types ?? []
        let concealed = MacClipboardRead.isConcealed(boardTypes.map(\.rawValue))
        let text = concealed ? nil : board.string(forType: .string)
        let types = boardTypes.map { type in
            MacPasteboardType(
                identifier: type.rawValue,
                bytes: type == .string ? text?.utf8.count : nil
            )
        }
        guard board.changeCount == changeCount else { return nil }
        return MacPasteboardContents(
            text: text,
            concealed: concealed,
            types: types,
            changeCount: changeCount
        )
    }

    @MainActor public func write(text: String) -> Bool {
        MacClipboard.copy(text)
    }
}

public func defaultMacPasteboardSource() -> any MacPasteboardSource {
    return SystemMacPasteboardSource()
}


public enum MacClipboardRead {
    package static let agentWrite = Mutex<Int?>(nil)

    static func isConcealed(_ types: [String]) -> Bool {
        types.contains("org.nspasteboard.ConcealedType") || types.contains("org.nspasteboard.TransientType")
    }

    package static func copied(since count: Int?) -> (count: Int, kind: String, concealed: Bool, byAgent: Bool)? {
        let board = NSPasteboard.general
        let current = board.changeCount
        guard current != count else { return nil }
        let types = board.types?.map(\.rawValue) ?? []
        guard board.changeCount == current else { return nil }
        let kind: String
        if types.contains(UTType.fileURL.identifier) { kind = "file" }
        else if types.contains(where: { UTType($0)?.conforms(to: .image) == true }) { kind = "image" }
        else if types.contains(UTType.url.identifier) { kind = "url" }
        else if types.contains(where: isTextType) { kind = "text" }
        else { kind = "other" }
        return (current, kind, isConcealed(types), agentWrite.withLock { $0 == current })
    }

    public static let defaultMaxChars = 8_000
    public static let hardMaxChars = 32_000
    public static let minMaxChars = 0
    public static let maxWriteChars = 100_000

    public static func clampedMaxChars(_ requested: Int?) -> Int {
        guard let requested else { return defaultMaxChars }
        return min(max(requested, minMaxChars), hardMaxChars)
    }

    public struct RedactedLine: Sendable, Equatable {
        public let line: Int
        public let reason: String
    }

    public struct Redaction: Sendable, Equatable {
        public let text: String
        public let redactedLines: [RedactedLine]
        public var didRedact: Bool { !redactedLines.isEmpty }
    }

    public static func redacted(_ raw: String, matchingLine: (String) -> String? = { $0 }) -> Redaction {
        var lines: [String] = []
        var flagged: [RedactedLine] = []
        var previousLine: String?
        for (index, line) in raw.components(separatedBy: "\n").enumerated() {
            guard let match = matchingLine(line) else { lines.append(line); continue }
            let redacted = MacScreenViewTextRedaction.redactedLegendString(
                match, valueChars: match.count, under: previousLine
            )
            var reason: String?
            if case .object(let details) = redacted,
               case .string(let sharedReason)? = details["reason"] {
                reason = sharedReason
            } else if let label = previousLine?.trimmingCharacters(in: .whitespacesAndNewlines),
                      label.hasSuffix(":"),
                      MacScreenViewTextRedaction.looksLikeSecretLabel(label),
                      !match.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                reason = "labeled_secret_nearby"
            }
            previousLine = match
            if let reason {
                flagged.append(RedactedLine(line: index + 1, reason: reason))
                lines.append("[redacted: \(reason)]")
            } else {
                lines.append(line)
            }
        }
        return Redaction(text: lines.joined(separator: "\n"), redactedLines: flagged)
    }

    public static func truncated(_ text: String, maxChars: Int) -> (text: String, truncated: Bool) {
        guard text.count > maxChars else { return (text, false) }
        return (String(text.prefix(maxChars)), true)
    }

    public static func typesJSON(_ types: [MacPasteboardType]) -> JSONValue {
        .array(types.map { type in
            var row: [String: JSONValue] = ["type": .string(type.identifier)]
            if let bytes = type.bytes { row["bytes"] = .int(Int64(bytes)) }
            return .object(row)
        })
    }

    public static func hasNonTextTypes(_ types: [MacPasteboardType]) -> Bool {
        types.contains { !isTextType($0.identifier) }
    }

    static func isTextType(_ identifier: String) -> Bool {
        let lower = identifier.lowercased()
        return lower.hasPrefix("public.utf")
            || lower.hasPrefix("public.plain-text")
            || lower.hasPrefix("public.text")
            || lower == "public.rtf"
            || lower == "public.html"
            || lower.hasPrefix("com.apple.traditional-mac-plain-text")
            || lower.hasPrefix("nsstringpboardtype")
    }
}
