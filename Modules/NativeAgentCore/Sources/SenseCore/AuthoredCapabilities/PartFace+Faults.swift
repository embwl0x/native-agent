import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFace+Faults.swift` | The faults one walk of a proposed face finds: each at its structured path in the face (keys and indexes, shared by the message and repair, a key never read as navigation and quoted JSON-escaped), saying only what kind of thing was given there (never its content) and what that part takes, each teaching said once; one per path, a decode fault dropped where a walk fault already covers its place, the first 12 by location kept with a count of all up to 64, past which no more paths are held and the count reads more than 64; refused as one `bad_face` whose `path` is the first fault's |

extension PartFace {
    public struct Faulted: Error, Sendable {
        public let failure: PartCallError
        public let path: String
        package let repairs: [JSONValue]
    }

    package enum PathStep: Hashable {
        case key(String)
        case index(Int)

        package var said: String {
            switch self {
            case .index(let index): return "[\(index)]"
            case .key(let key) where !key.isEmpty && key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }):
                return "." + key
            case .key(let key):
                var said = "["
                JSONValue.encodeString(key, into: &said)
                return said + "]"
            }
        }
    }

    struct Path: Hashable, Comparable {
        private static let leading = ["id", "kind", "key", "title", "line", "tone", "columns", "opened", "detail", "sections"]
        var steps: [PathStep] = []

        subscript(_ key: String) -> Path { Path(steps: steps + [.key(key)]) }
        subscript(_ index: Int) -> Path { Path(steps: steps + [.index(index)]) }

        var said: String { "face" + steps.map(\.said).joined() }

        func overlaps(_ other: Path) -> Bool { other.steps.starts(with: steps) || steps.starts(with: other.steps) }

        static func < (lhs: Path, rhs: Path) -> Bool {
            for (left, right) in zip(lhs.steps, rhs.steps) where left != right {
                switch (left, right) {
                case (.index(let one), .index(let other)): return one < other
                case (.index, .key): return true
                case (.key, .index): return false
                case (.key(let one), .key(let other)):
                    let first = leading.firstIndex(of: one) ?? leading.count, second = leading.firstIndex(of: other) ?? leading.count
                    return first != second ? first < second : one < other
                }
            }
            return lhs.steps.count < rhs.steps.count
        }
    }

    final class Faults {
        struct Fault {
            let path: Path
            let words: String
            let teach: String?
            let remove: Bool
        }

        static let listed = 12
        static let counted = 64
        let face: JSONValue
        private(set) var first: [Fault] = []
        private(set) var past = false
        private var seen: Set<Path> = []

        init(face: JSONValue) { self.face = face }

        var count: Int { seen.count }
        var isEmpty: Bool { seen.isEmpty }

        func add(_ path: Path, _ words: String, teach: String? = nil, remove: Bool = false) {
            guard !seen.contains(path), !first.contains(where: { $0.path == path }) else { return }
            if seen.count < Self.counted { seen.insert(path) } else { past = true }
            guard first.count < Self.listed || path < first[first.count - 1].path else { return }
            first.insert(Fault(path: path, words: words, teach: teach, remove: remove), at: first.firstIndex { path < $0.path } ?? first.count)
            if first.count > Self.listed { first.removeLast() }
        }

        func meets(_ path: Path) -> Bool { seen.contains { $0.overlaps(path) } }

        func decoded(_ path: Path, _ words: String, teach: String?) {
            guard !past, !meets(path) else { return }
            add(path, words, teach: teach)
        }

        var refusal: Faulted {
            var taught: Set<String> = []
            let many = past ? "more than \(count)" : "\(count)"
            var lines = [count == 1 ? "The face has one fault:" : "The face has \(many) faults, listed from its top; fix them all at once:"]
            var repairs: [JSONValue] = []
            for (index, fault) in first.enumerated() {
                let at = fault.path.said
                repairs.append(.object(["at": .string(at), "value": fault.remove ? .null : .string("<what belongs there>")]))
                var line = "\(index + 1). \(at) (given \(given(fault.path))): \(fault.words)"
                if let teach = fault.teach, taught.insert(teach).inserted { line += " " + teach }
                lines.append(line)
            }
            if past || count > first.count {
                lines.append("…and " + (past ? "more than \(count - first.count)" : "\(count - first.count) more") + " past these.")
            }
            return Faulted(failure: PartCallError(code: "bad_face", message: lines.joined(separator: "\n")), path: first.first?.path.said ?? "face", repairs: repairs)
        }

        private func given(_ path: Path) -> String {
            var node: JSONValue? = face
            for step in path.steps {
                switch step {
                case .key(let key): node = node?.objectValue?[key]
                case .index(let index): node = node?.arrayValue.flatMap { $0.indices.contains(index) ? $0[index] : nil }
                }
            }
            switch node {
            case nil: return "nothing"
            case .null?: return "null"
            case .bool?: return "a Boolean"
            case .int?, .double?: return "a number"
            case .string(let text)?: return "text of \(text.count) characters"
            case .array(let items)?: return "a list of \(items.count)"
            case .object(let fields)?: return "an object with \(fields.count) keys"
            }
        }
    }

    static func holds(_ part: String, _ keys: [String]) -> String {
        part + " holds: " + keys.joined(separator: ", ") + (keys.contains { $0.hasSuffix("?") } ? " (? marks what may be left out)." : ".")
    }
}
