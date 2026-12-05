import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `AppActions+SenseVerbs.swift` | Sense actions and their offered declarations |

extension AppActions {
    static func matchingSenses(_ query: String, records: [SenseRecord]) -> [SenseRecord] {
        let asked = intentWords(query)
        return records.filter { record in
            intentWords(record.corner.key + " " + record.id + " " + record.verbs.joined(separator: " "))
                .contains { asked.contains($0) }
        }
    }

    static func senses(records: [SenseRecord]? = nil, catalog: [AppAction]? = nil, dataRoot: URL = PersistenceCore.defaultDataRoot(),
        turn: Turn?) throws -> [AppAction] {
        let records = try records ?? FileSenseRegistry(dataRoot: dataRoot).presentationRecords()
        let catalog = try catalog ?? seedActions
        let scope = turn?.verifiedSessionID ?? ""
        var seen: Set<String> = []
        let views = SenseDoorViews.shared.latest.filter { view in
            view.scope == scope && view.record.verbsEnabled && records.contains {
                $0.id == view.record.id && $0.version == view.record.version && $0.verbsEnabled && $0.disabledBy != "owner"
            }
        }
        let reads = try records.filter { $0.status == .on && $0.disabledBy != "owner" }.map { record in
            let id: String
            let input: [String: JSONValue]
            switch record.corner {
            case .app(let bundle): id = "mac.look"; input = bundle == "*" ? [:] : ["app": .string(bundle)]
            case .fileKind(let kind): id = "files.read"; input = ["path": .string("<absolute path to .\(kind) file>")]
            case .site(let host): id = "web.read"; input = ["url": .string("https://\(host)/<path>")]
            default: id = "sense.versions"; input = ["sense_id": .string(record.id)]
            }
            guard let reader = catalog.first(where: { $0.id == id }) else {
                throw SenseFailure(code: "reader_action_missing", message: """
                    Sense \(record.id) requires \(id), which is missing from the checked action catalog. Repair its action registration.
                    """)
            }
            return AppAction(id, record.corner.key, "Read \(record.id) · \(record.corner.key)", reader.argSpecs,
                toolClass: .read, warn: reader.warn, tool: reader.tool, input: reader.input.merging(input) { _, bound in bound },
                read: true,
                scope: ([record.id, record.corner.key, record.grownBecause ?? ""] + record.verbs).joined(separator: " "),
                schema: schema(reader).map { LLMToolSchema(name: reader.tool,
                    toolClass: .read,
                    description: "Read \(record.id) · \(record.corner.key)", parametersJSON: $0.parametersJSON) },
                part: record.id, folded: reader.folded)
        }
        return reads + views.flatMap { view in
            view.page.things.flatMap { thing in
                thing.verbs.compactMap { verb -> AppAction? in
                    let id = "sense.\(view.record.id).\(verb)"
                    guard seen.insert(id).inserted else { return nil }
                    return AppAction(id, view.page.corner.key, verb + " " + thing.name, [.required("address"), .optional("args", .open(reason: "The installed sense declares its own verbs."))], tool: "sense_act",
                        input: ["sense_id": .string(view.record.id), "verb": .string(verb)],
                        scope: ([view.record.id, view.record.corner.key, view.page.title, thing.detail ?? ""] + view.record.verbs).joined(separator: " "),
                        part: view.record.id)
                }
            }
        }
    }
}
