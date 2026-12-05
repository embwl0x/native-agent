import CoreServices
import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacAppAnatomy+AppIntents.swift` | Read checked App Intents metadata and localization |

extension MacAppAnatomy {
    private struct IntentMetadata: Decodable {
        struct ValueType: Decodable {
            let name: String

            private enum Key: String, CodingKey {
                case entity, linkEnumeration, primitive, intents, searchCriteria, array
                case wrapper, typeName, identifier, typeIdentifier, memberValueType
            }

            init(from decoder: any Decoder) throws {
                let scalar = try decoder.singleValueContainer()
                if let name = try? scalar.decode(String.self) {
                    self.name = name
                    return
                }
                let tags = try decoder.container(keyedBy: Key.self)
                guard tags.allKeys.count == 1, let tag = tags.allKeys.first, decoder.codingPath.count < 32 else {
                    throw DecodingError.dataCorruptedError(in: scalar, debugDescription: "Unrecognized intent value type.")
                }
                let body = try tags.nestedContainer(keyedBy: Key.self, forKey: tag)
                    .nestedContainer(keyedBy: Key.self, forKey: .wrapper)
                switch tag {
                case .entity: name = try body.decode(String.self, forKey: .typeName)
                case .linkEnumeration: name = try body.decode(String.self, forKey: .identifier)
                case .primitive, .intents, .searchCriteria:
                    name = "\(tag.rawValue):\(try body.decode(Int.self, forKey: .typeIdentifier))"
                case .array:
                    name = "[\(try body.decode(Self.self, forKey: .memberValueType).name)]"
                default:
                    throw DecodingError.dataCorruptedError(in: scalar, debugDescription: "Unrecognized intent value type.")
                }
            }
        }

        struct Title: Decodable {
            let key: String
            let table: String?
        }
        struct Action: Decodable {
            struct Parameter: Decodable {
                let name: String
                let type: String?
                let optional: Bool?
                let unrecognizedType: Bool

                private enum CodingKeys: String, CodingKey { case name, type, valueType, optional, isOptional }

                init(from decoder: any Decoder) throws {
                    let fields = try decoder.container(keyedBy: CodingKeys.self)
                    name = try fields.decode(String.self, forKey: .name)
                    optional = try fields.decodeIfPresent(Bool.self, forKey: .isOptional)
                        ?? fields.decodeIfPresent(Bool.self, forKey: .optional)
                    let value = Result {
                        try fields.decodeIfPresent(ValueType.self, forKey: .valueType)
                            ?? fields.decodeIfPresent(ValueType.self, forKey: .type)
                    }
                    type = (try? value.get())?.name
                    if case .failure = value { unrecognizedType = true } else { unrecognizedType = false }
                }
            }
            let identifier: String
            let title: Title?
            let isDiscoverable: Bool?
            let parameters: [Parameter]?
            let outputType: String?
            let unrecognizedOutputType: Bool
            let unrecognizedDetails: Bool

            private enum CodingKeys: String, CodingKey { case identifier, title, isDiscoverable, parameters, outputType }

            init(from decoder: any Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                identifier = try fields.decode(String.self, forKey: .identifier)
                title = try fields.decodeIfPresent(Title.self, forKey: .title)
                isDiscoverable = try fields.decodeIfPresent(Bool.self, forKey: .isDiscoverable)
                let parameters = Result { try fields.decodeIfPresent([Parameter].self, forKey: .parameters) }
                let output = Result { try fields.decodeIfPresent(ValueType.self, forKey: .outputType) }
                self.parameters = try? parameters.get()
                outputType = (try? output.get())?.name
                if case .failure = output { unrecognizedOutputType = true } else { unrecognizedOutputType = false }
                switch (parameters, output) {
                case (.success, .success): unrecognizedDetails = false
                default: unrecognizedDetails = true
                }
            }
        }
        struct Shortcut: Decodable {
            let actionIdentifier: String
            let shortTitle: Title?
        }
        let actions: [Action]
        let autoShortcuts: [Shortcut]?

        private enum CodingKeys: String, CodingKey { case actions, autoShortcuts }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let records = try values.superDecoder(forKey: .actions)
            if (try? records.unkeyedContainer()) != nil {
                actions = try values.decode([Action].self, forKey: .actions)
            } else {
                actions = try values.decode([String: Action].self, forKey: .actions)
                    .sorted(by: { $0.key < $1.key }).map(\.value)
            }
            autoShortcuts = try values.decodeIfPresent([Shortcut].self, forKey: .autoShortcuts)
        }
    }

    private func stringsTable(_ name: String, bundle: URL) throws -> [String: String] {
        guard isResourceName(name), let compact = resource("Contents/Resources/" + name + ".loctable", under: bundle) else {
            return [:]
        }
        do {
            let handle = try FileSystemActions.openRegularReadHandle(compact)
            defer { try? handle.close() }
            guard let plist = try propertyList(handle) else { return [:] }
            let localized = plist.compactMapValues { $0 as? [String: String] }
            let preferred = Bundle.preferredLocalizations(from: localized.keys.sorted())
            return preferred.reversed().reduce(into: [:]) { strings, locale in
                strings.merge(localized[locale] ?? [:]) { _, preferred in preferred }
            }
        } catch let error as FileSystemActions.FileReadFailure where error.code == "file_not_found" {
            guard let located = Bundle.url(forResource: name, withExtension: "strings", subdirectory: nil, in: bundle),
                  let path = NativeAgentWorkspaceRoot.relativePath(located.standardizedFileURL.path, under: bundle.path),
                  let url = resource(path, under: bundle) else { return [:] }
            let handle = try FileSystemActions.openRegularReadHandle(url)
            defer { try? handle.close() }
            return try propertyList(handle) as? [String: String] ?? [:]
        }
    }

    func appIntents(root: URL) throws -> JSONValue {
        let metadataPath = "Contents/Resources/Metadata.appintents/extract.actionsdata"
        let limit = Self.fileLimit
        var sources: [JSONValue] = []
        var actionRows: [JSONValue] = []
        var shortcutRows: [JSONValue] = []
        var found = false
        var firstFailure: String?
        var truncated = false
        var remainingBytes = 23 * 1024
        var siblingCapacity = 16
        var seenInodes: [dev_t: Set<UInt64>] = [:]
        func fits(_ row: JSONValue) -> Bool {
            guard let size = (try? row.serialize(pretty: false))?.utf8.count, size + 1 <= remainingBytes else {
                truncated = true
                return false
            }
            remainingBytes -= size + 1
            return true
        }
        func recordFailure(_ reason: String, at path: String) {
            if firstFailure == nil { firstFailure = reason }
            let row: JSONValue = .object(["path": text(path, limit: 512), "status": .string("unavailable"), "reason": .string(reason)])
            if fits(row) { sources.append(row) }
        }
        func probe(bundle: URL, path: String) throws {
            try Task.checkCancellation()
            guard let url = resource(path, under: root) else { return recordFailure("invalid_metadata_resource", at: path) }
            let data: Data
            do {
                let handle = try FileSystemActions.openRegularReadHandle(url)
                defer { try? handle.close() }
                guard let revision = BundleRevision(handle.fileDescriptor) else {
                    return recordFailure("metadata_unreadable", at: path)
                }
                guard seenInodes[revision.device, default: []].insert(revision.generation.inode).inserted else { return }
                data = try handle.read(upToCount: limit + 1) ?? Data()
            } catch let error as FileSystemActions.FileReadFailure where error.code == "file_not_found" {
                return
            } catch let error as FileSystemActions.FileReadFailure
                where error.code == "path_not_allowed" || error.code == "unsupported_file_type" {
                return recordFailure("invalid_metadata_resource", at: path)
            } catch {
                return recordFailure("metadata_unreadable", at: path)
            }
            guard data.count <= limit else { return recordFailure("metadata_exceeds_size_limit", at: path) }
            let metadata: IntentMetadata
            do {
                metadata = try JSONDecoder().decode(IntentMetadata.self, from: data)
            } catch DecodingError.dataCorrupted(_) {
                return recordFailure("corrupt_json", at: path)
            } catch {
                return recordFailure("unrecognized_schema", at: path)
            }
            found = true
            let source = text(path, limit: 512)
            let row: JSONValue = .object(["path": source, "status": .string("available")])
            guard fits(row) else { return }
            sources.append(row)

            let shortcuts = metadata.autoShortcuts ?? []
            let shortcutCapacity = 32 - shortcutRows.count
            let actionCapacity = 128 - actionRows.count
            truncated = truncated || shortcuts.count > shortcutCapacity || metadata.actions.count > actionCapacity
            let admittedShortcuts = shortcuts.prefix(shortcutCapacity)
            let admittedActions = metadata.actions.prefix(actionCapacity)
            let titles = admittedShortcuts.compactMap(\.shortTitle) + admittedActions.compactMap(\.title)
            var tables: [String: [String: JSONValue]] = [:]
            func writeTitle(_ title: IntentMetadata.Title?, field: String, into row: inout [String: JSONValue]) {
                row[field] = .null
                guard let title else { return }
                if let table = title.table {
                    if tables[table] == nil {
                        let keys = Set(titles.lazy.filter { $0.table == table }.map(\.key))
                        let strings = (try? stringsTable(table, bundle: bundle)) ?? [:]
                        tables[table] = strings.filter { keys.contains($0.key) && !$0.value.isEmpty }.mapValues { text($0) }
                    }
                    if let value = tables[table]?[title.key] {
                        row[field] = value
                        return
                    }
                }
                row[field + "_key"] = text(title.key)
            }
            for shortcut in admittedShortcuts {
                try Task.checkCancellation()
                var row = ["source": source, "action_identifier": text(shortcut.actionIdentifier)]
                writeTitle(shortcut.shortTitle, field: "short_title", into: &row)
                guard fits(.object(row)) else { break }
                shortcutRows.append(.object(row))
            }
            for action in admittedActions {
                try Task.checkCancellation()
                var row = ["source": source, "identifier": text(action.identifier),
                           "discoverable": action.isDiscoverable.map(JSONValue.bool) ?? .null]
                writeTitle(action.title, field: "title", into: &row)
                if let parameters = action.parameters {
                    let clipped = parameters.count > 16
                    truncated = truncated || clipped
                    row["parameters_truncated"] = .bool(clipped)
                    row["parameters"] = .array(parameters.prefix(16).map { parameter in
                        var fields = ["name": text(parameter.name), "type": parameter.type.map { text($0) } ?? .null,
                                      "optional": parameter.optional.map(JSONValue.bool) ?? .null]
                        if parameter.unrecognizedType { fields["type_reason"] = .string("unrecognized_type") }
                        return .object(fields)
                    })
                }
                if let outputType = action.outputType { row["output_type"] = text(outputType) }
                if action.unrecognizedOutputType { row["output_type_reason"] = .string("unrecognized_type") }
                if action.unrecognizedDetails { row["details_reason"] = .string("unrecognized_action_details") }
                guard fits(.object(row)) else { break }
                actionRows.append(.object(row))
            }
        }
        func listing(_ path: String, suffix: String, kind: String) throws -> [String] {
            guard let url = resource(path, under: root) else {
                recordFailure("invalid_\(kind)_directory", at: path)
                return []
            }
            do {
                let listing = try resourceNames(at: url, suffix: suffix)
                if listing.truncated {
                    truncated = true
                    recordFailure("\(kind)_scan_limit", at: path)
                }
                return listing.names
            } catch VerifiedPath.Failure.notFound {
                return []
            } catch VerifiedPath.Failure.symlinkComponent(_) {
                recordFailure("invalid_\(kind)_directory", at: path)
                return []
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                recordFailure("\(kind)_directory_unreadable", at: path)
                return []
            }
        }
        func probeBundle(_ bundle: URL, prefix: String) throws {
            try probe(bundle: bundle, path: prefix + metadataPath)
            let resources = prefix + "Contents/Resources"
            let siblings = try listing(resources, suffix: ".appintents", kind: "metadata")
                .filter { $0 != "Metadata.appintents" }
            if siblings.count > siblingCapacity {
                truncated = true
                recordFailure("metadata_scan_limit", at: resources)
            }
            for name in siblings.prefix(siblingCapacity) {
                siblingCapacity -= 1
                try probe(bundle: bundle, path: resources + "/" + name + "/extract.actionsdata")
            }
        }
        try probeBundle(root, prefix: "")
        for path in ["Contents/PlugIns", "Contents/Extensions"] {
            for name in try listing(path, suffix: ".appex", kind: "extension") {
                let bundlePath = path + "/" + name
                guard let bundle = resource(bundlePath, under: root) else {
                    recordFailure("invalid_extension_directory", at: bundlePath)
                    continue
                }
                try probeBundle(bundle, prefix: bundlePath + "/")
            }
        }
        var result: [String: JSONValue] = [
            "status": .string(found ? (firstFailure == nil ? "available" : "partial") : (firstFailure == nil ? "absent" : "unavailable")),
            "informational_only": .bool(true), "sources": .array(sources),
            "actions": .array(actionRows), "app_shortcuts": .array(shortcutRows), "truncated": .bool(truncated),
            "execution_note": .string("App Intents metadata is informational only. host.app.intent is disabled."),
        ]
        if let firstFailure { result["reason"] = .string(firstFailure) }
        else if !found { result["reason"] = .string("metadata_file_absent") }
        return .object(result)
    }
}
