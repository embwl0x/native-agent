import Foundation
import PersistenceCore
// Blueprint: | `MakeStudio+Evidence.swift` | The ordered, text-free addresses a version was checked against, their exact windows, coverage and revisions, and the scoped reads that can open them |

extension MakeStudio.Version {
    package func evidenceAddress(_ ref: String) -> String? {
        evidence == nil ? nil : "\(ref)@\(n)"
    }
}

extension MakeStudio {
    package struct Evidence: Codable, Sendable, Equatable {
        enum Source: Codable, Sendable, Equatable {
            case message(session: String, id: String)
            case file(path: String, version: String, mode: String, at: Double?)
            case receipt(session: String?, turn: String, id: String, fields: [String])
        }

        let source: Source
        let offset: Int64
        let count: Int64
        let revision: String
        package let coverage: String

        package static func reading(_ call: [String: JSONValue], answer: [String: JSONValue], row: Int?, coverage: String) throws -> (Evidence, JSONValue)? {
            guard let window = window(call, answer: answer, row: row, coverage: coverage) else { return nil }
            let digest = try window.value.serializedSHA256()
            return (Evidence(source: window.source, offset: window.offset, count: window.count, revision: digest, coverage: window.coverage), window.value)
        }

        package static func checkedSuffix(_ call: [String: JSONValue], answer: [String: JSONValue], coverage: String) -> String? {
            if window(call, answer: answer, row: nil, coverage: coverage) != nil { return "" }
            guard let rows = (answer["traces"] ?? answer["evidence"])?.arrayValue else { return nil }
            for index in rows.indices where window(call, answer: answer, row: index, coverage: coverage) != nil {
                return "#\(index)"
            }
            return nil
        }

        private static func window(_ call: [String: JSONValue], answer: [String: JSONValue], row: Int?, coverage: String)
            -> (source: Source, offset: Int64, count: Int64, coverage: String, value: JSONValue)? {
            guard let action = call["action"]?.stringValue, let args = call["args"]?.objectValue else { return nil }
            let source: Source, offset: Int64, count: Int64, value: JSONValue
            var extent = coverage
            switch action {
            case "make.read":
                guard let row, let entries = answer["evidence"]?.arrayValue, entries.indices.contains(row),
                      let entry = entries[row].objectValue,
                      let fields = entry["value"]?.objectValue, let extent = (entry["now"] ?? entry["coverage"])?.stringValue else { return nil }
                return window(entry, answer: fields, row: nil, coverage: extent)
            case "chat.message" where row == nil:
                guard let session = answer["session_id"]?.nonblankString, let id = answer["message_id"]?.nonblankString,
                      let start = answer["offset"]?.integerValue, let length = answer["returned_characters"]?.integerValue,
                      let text = answer["text"]?.stringValue, Int64(text.count) == length else { return nil }
                source = .message(session: session, id: id)
                (offset, count) = (start, length)
                let keys = ["message_id", "session_id", "offset", "returned_characters", "text", "role", "timestamp", "total_characters",
                            "authorship", "origin", "steered_by", "untrusted_remote_data", "whose"]
                value = .object(answer.filter { keys.contains($0.key) })
            case "files.read" where row == nil:
                guard let path = answer["path"]?.nonblankString, let version = answer["version"]?.nonblankString,
                      let mode = answer["read_mode"]?.nonblankString, answer["encoding"] != .string("base64"),
                      (answer["content"] ?? answer["excerpt"])?.stringValue != nil else { return nil }
                source = .file(path: path, version: version, mode: mode, at: args["at"]?.finiteDoubleValue)
                let keys = ["path", "version", "read_mode", "content", "excerpt", "offset", "returned_bytes", "start_line", "end_line", "coverage"]
                value = .object(answer.filter { keys.contains($0.key) })
                if mode == "bytes" {
                    guard let start = answer["offset"]?.integerValue, let length = answer["returned_bytes"]?.integerValue else { return nil }
                    (offset, count) = (start, length)
                } else {
                    let span = answer["coverage"]?.objectValue
                    guard ["lines", "pdf", "word"].contains(mode),
                          let first = (span?["from"] ?? answer["start_line"])?.integerValue,
                          let last = (span?["through"] ?? answer["end_line"])?.integerValue,
                          first > 0, last >= first else { return nil }
                    (offset, count) = (first, last - first + 1)
                }
            case "trace.receipts":
                guard let traces = answer["traces"]?.arrayValue, let index = row ?? (traces.count == 1 ? 0 : nil),
                      traces.indices.contains(index), let entry = traces[index].objectValue,
                      let id = entry["id"]?.nonblankString, let turn = entry["turn_id"]?.nonblankString, turn != "unknown" else { return nil }
                source = .receipt(session: entry["session_id"]?.stringValue, turn: turn, id: id, fields: JSONValue.stringArray(args["fields"]))
                (offset, count) = (0, 1)
                let trace = entry.filter { $0.key != "read_ref" }
                value = .object(["traces": .array([.object(trace)])])
                if entry["payload_truncated"] == .bool(true) { extent = "clipped" }
            default: return nil
            }
            let first: Int64 = action == "files.read" && answer["read_mode"] != .string("bytes") ? 1 : 0
            if extent == "complete", offset > first || answer["has_more"] == .bool(true) || answer["coverage"]?.objectValue?["complete"] == .bool(false) {
                extent = "partial"
            }
            return (source, offset, count, extent, value)
        }

        package var call: (action: String, args: [String: JSONValue]) {
            switch source {
            case .message(let session, let id):
                return ("chat.message", ["session_id": .string(session), "message_id": .string(id),
                                         "offset": .int(offset), "limit": .int(max(1, count))])
            case .file(let path, let version, let mode, let at):
                var args: [String: JSONValue] = ["path": .string(path), "version": .string(version)]
                if let at {
                    args["at"] = .double(at)
                } else {
                    args[mode == "bytes" ? "offset" : "start_line"] = .int(offset)
                    args[mode == "bytes" ? "max_bytes" : "max_lines"] = .int(max(1, count))
                }
                return ("files.read", args)
            case .receipt(let session, let turn, let id, let fields):
                var args: [String: JSONValue] = ["receipt_id": .string(id), "turn_id": .string(turn)]
                args["session_id"] = session.map(JSONValue.string)
                if !fields.isEmpty { args["fields"] = .array(fields.map(JSONValue.string)) }
                return ("trace.receipts", args)
            }
        }

        package func state(comparedWith now: Self) -> String {
            guard source == now.source, offset == now.offset, count == now.count, revision == now.revision else { return "changed" }
            return coverage == now.coverage ? "same" : "coverage_changed"
        }
    }
}
