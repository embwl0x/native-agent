import Foundation
import NativeAgentShared
// Blueprint: | `SelfInMind.swift` | `SelfInMind`: the parts of itself the agent holds in mind, their blocks and their reconciliation |

public enum SelfInMind {
    public static let canonical = "canonical"
    public static let documents = ["SOUL", "VOICE", "GROWTH", "MEMORY", "AGENTS", "USER"]
    public static let changed = Notification.Name("com.nativeagent.self.changed")
    public static let surfacePrefix = "surface:"
    public static let undertakenPrefix = "undertaken:"

    public enum Author: String, Sendable, Codable {
        case agent
        case user
        case lesson
        case memory
        case account
    }

    public struct Part: Sendable, Equatable, Codable {
        public let id: String
        public let persona: String
        public let document: String
        public let position: Int
        public let text: String
        public let author: Author
        public let origin: String?
        public let arrivedAt: String

        public init(id: String, persona: String, document: String, position: Int, text: String,
                    author: Author, origin: String?, arrivedAt: String) {
            self.id = id
            self.persona = persona
            self.document = document
            self.position = position
            self.text = text
            self.author = author
            self.origin = origin
            self.arrivedAt = arrivedAt
        }
    }

    public struct Change: Sendable, Equatable {
        public let persona: String
        public let document: String
        public let before: String?
        public let after: String?
        public let arrived: [Part]
        public let left: [Part]

        public var changed: Bool { !SelfInMind.same(before, after) }
        public var digest: String? { after.map { SHA256Hex.of(Data($0.utf8)) } }
    }

    public struct Reconciled: Sendable, Equatable {
        public struct Kept: Sendable, Equatable {
            public let part: Part
            public let position: Int
            public let text: String
        }
        public struct Arrived: Sendable, Equatable {
            public let position: Int
            public let text: String
        }
        public let kept: [Kept]
        public let arrived: [Arrived]
        public let left: [Part]
    }

    public static func surfaceDocument(_ surface: String) -> String { surfacePrefix + surface }

    public static func text(_ parts: [Part]) -> String? {
        parts.isEmpty ? nil : parts.map(\.text).joined()
    }

    public static func texts(_ parts: [Part]) -> [String: [String: String]] {
        var grouped: [String: [String: [Part]]] = [:]
        for part in parts { grouped[part.persona, default: [:]][part.document, default: []].append(part) }
        return grouped.mapValues { documents in
            documents.compactMapValues { text($0.sorted { $0.position < $1.position }) }
        }
    }

    public static func blocks(_ text: String) -> [String] {
        var blocks: [String] = []
        var block = ""
        var line = ""
        var hasWords = false
        var inGap = false
        func take(_ line: String) {
            let blank = line.allSatisfy(\.isWhitespace)
            if !blank, hasWords, inGap {
                blocks.append(block)
                block = ""
                hasWords = false
                inGap = false
            }
            block += line
            if blank { inGap = hasWords } else { hasWords = true }
        }
        for character in text {
            line.append(character)
            if character.isNewline {
                take(line)
                line = ""
            }
        }
        if !line.isEmpty { take(line) }
        if !block.isEmpty { blocks.append(block) }
        return blocks
    }

    public static func reconcile(present: [Part], blocks: [String], leaving: Set<String> = []) -> Reconciled {
        var waiting: [String: [Part]] = [:]
        for part in present.sorted(by: { $0.position < $1.position }) where !leaving.contains(part.id) {
            waiting[words(part.text), default: []].append(part)
        }
        var kept: [Reconciled.Kept] = []
        var arrived: [Reconciled.Arrived] = []
        for (position, block) in blocks.enumerated() {
            let key = words(block)
            if var same = waiting[key], !same.isEmpty {
                kept.append(.init(part: same.removeFirst(), position: position, text: block))
                waiting[key] = same
            } else {
                arrived.append(.init(position: position, text: block))
            }
        }
        let held = Set(kept.map(\.part.id))
        return Reconciled(kept: kept, arrived: arrived, left: present.filter { !held.contains($0.id) })
    }

    static func words(_ block: String) -> String {
        block.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func same(_ one: String?, _ other: String?) -> Bool {
        switch (one, other) {
        case (nil, nil): true
        case (let one?, let other?): one.utf8.elementsEqual(other.utf8)
        default: false
        }
    }

    public static func requireHeld(persona: String, document: String) throws {
        let scalars = document.unicodeScalars
        let surface = scalars.starts(with: surfacePrefix.unicodeScalars)
            ? String(String.UnicodeScalarView(scalars.dropFirst(surfacePrefix.unicodeScalars.count))) : nil
        let named = surface ?? persona
        let safe = !named.isEmpty && !named.hasPrefix(".") && !named.contains("/") && !named.contains("\u{0}")
        guard safe, surface != nil ? persona == canonical : documents.contains(document) else {
            throw MemoryV2Error.underlying("No such part of the self: persona \(persona), document \(document).")
        }
    }
}
