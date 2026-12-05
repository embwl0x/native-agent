import Foundation
import Synchronization
import PersistenceCore
// Blueprint: | `OwnedProgramRunner+ReadContent.swift` | Owner-declared read projections and replay dependency digests |

extension OwnedProgramRunner {
    /// Use owner-declared volatile projections for journal comparisons while returning the complete result to the script.
    public final class ReadContent: Sendable {
        private let declarations = Mutex<[(value: JSONValue, content: JSONValue)]>([])
        private let dependencies = Mutex<[JSONValue]>([])
        public func record(_ value: JSONValue, content: JSONValue) {
            guard value != content else { return }
            declarations.withLock { $0.append((value, content)) }
        }
        public func depend(on content: JSONValue) {
            dependencies.withLock { $0.append(content) }
        }
        var projections: JSONValue {
            declarations.withLock { declarations in
                .array(declarations.map { .object(["value": $0.value, "content": $0.content]) })
            }
        }
        func include(_ projections: JSONValue) {
            guard case .array(let entries) = projections else { return }
            for entry in entries {
                if case .object(let fields) = entry, let value = fields["value"], let content = fields["content"] {
                    record(value, content: content)
                }
            }
        }
        func normalize(_ value: JSONValue) -> JSONValue {
            let declarations = self.declarations.withLock { $0 }
            func project(_ value: JSONValue) -> JSONValue {
                switch value {
                case .object(var fields):
                    for declaration in declarations {
                        if case .object(let envelope) = declaration.value, case .object(let content) = declaration.content,
                           envelope.allSatisfy({ fields[$0.key] == $0.value }) {
                            for key in envelope.keys { fields[key] = content[key] }
                        }
                    }
                    return .object(fields.mapValues(project))
                case .array(let items): return .array(items.map(project))
                case .string(var text):
                    for declaration in declarations {
                        if case .string(let token) = declaration.value, case .string(let content) = declaration.content {
                            text = text.replacingOccurrences(of: token, with: content)
                        }
                    }
                    return .string(text)
                default: return value
                }
            }
            return project(value)
        }
        func digest(_ value: JSONValue) throws -> String {
            let dependencies = self.dependencies.withLock { $0 }
            let content: JSONValue = if case .object(let fields) = value, let version = fields["version"] {
                .object(["version": version])
            } else { normalize(value) }
            return try JSONValue.array([content, .array(dependencies.map(normalize))]).digest
        }
    }
}
