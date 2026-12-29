import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacAppAnatomy+Scripting.swift` | Read and render a bounded app scripting dictionary |

extension MacAppAnatomy {
    func scripting(_ info: [String: Any], root: URL, includeXML: Bool) throws -> JSONValue {
        let appleScript = (info["NSAppleScriptEnabled"] as? Bool) == true
        guard let declared = info["OSAScriptingDefinition"] else {
            return appleScript ? unavailable("dynamic_sdef_requires_launch") : absent("no_scripting_dictionary_declared")
        }
        guard let name = declared as? String, isResourceName(name) else {
            return unavailable("invalid_OSAScriptingDefinition")
        }
        let fileName = name.lowercased().hasSuffix(".sdef") ? name : name + ".sdef"
        let path = "Contents/Resources/" + fileName
        guard let url = resource(path, under: root) else { return unavailable("invalid_dictionary_resource") }
        let data: Data
        do {
            let handle = try FileSystemActions.openRegularReadHandle(url)
            defer { try? handle.close() }
            data = try handle.read(upToCount: Self.fileLimit + 1) ?? Data()
        } catch let error as FileSystemActions.FileReadFailure where error.code == "file_not_found" {
            return unavailable(appleScript ? "dynamic_sdef_requires_launch" : "declared_dictionary_missing")
        } catch let error as FileSystemActions.FileReadFailure
            where error.code == "path_not_allowed" || error.code == "unsupported_file_type" {
            return unavailable("invalid_dictionary_resource")
        } catch {
            return unavailable("dictionary_unreadable")
        }
        guard data.count <= Self.fileLimit else { return unavailable("sdef_exceeds_limit") }
        let reader = ScriptingSummary(anatomy: self)
        let parser = XMLParser(data: data)
        unsafe parser.delegate = reader
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let parsed = parser.parse()
        try Task.checkCancellation()
        guard parsed, reader.dictionary else { return unavailable("sdef_parse_failed") }
        var result: [String: JSONValue] = [
            "status": .string(reader.includesExternalSuites ? (reader.suites.isEmpty ? "unavailable" : "partial") : "available"),
            "apple_script_enabled": .bool(appleScript),
            "sdef_path": text(path, limit: 1024), "suites": .array(reader.suites),
            "truncated": .bool(reader.truncated),
        ]
        if reader.includesExternalSuites { result["reason"] = .string("sdef_external_includes_not_read") }
        if reader.truncated { result["truncation_reason"] = .string("sdef_summary_limit") }
        if includeXML {
            if let xml = String(data: data, encoding: .utf8) {
                let clean = sanitized(xml, xml: true)
                let maximum = 48 * 1024
                let baseline = try JSONValue.object(result).serializedData(pretty: false).count
                let room = maximum - baseline - 96
                var lower = 0
                var upper = min(clean.utf8.count, 32_768)
                while lower < upper {
                    let candidate = (lower + upper + 1) / 2
                    let size = try JSONValue.string(clipped(clean, limit: candidate)).serializedData(pretty: false).count
                    if size <= room { lower = candidate } else { upper = candidate - 1 }
                }
                let kept = clipped(clean, limit: lower)
                let truncated = kept.utf8.count < clean.utf8.count
                result["sdef_xml"] = .string(kept)
                result["sdef_xml_truncated"] = .bool(truncated)
                if truncated {
                    result["truncated"] = .bool(true)
                    if !reader.truncated { result["truncation_reason"] = .string("sdef_xml_limit") }
                }
            } else {
                result["sdef_xml_reason"] = .string("sdef_xml_not_utf8")
            }
        }
        return .object(result)
    }

    private final class ScriptingSummary: NSObject, XMLParserDelegate {
        private struct Element {
            let name: String
            let key: String
            let depth: Int
            var fields: [String: JSONValue]
        }

        let anatomy: MacAppAnatomy
        var dictionary = false
        var includesExternalSuites = false
        var suites: [JSONValue] = []
        var truncated = false
        private var depth = 0
        private var elements: [Element] = []
        private var counts: [String: Int] = [:]
        private var remainingBytes = 44 * 1024

        init(anatomy: MacAppAnatomy) { self.anatomy = anatomy }

        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                    attributes attributeDict: [String: String]) {
            if Task.isCancelled { parser.abortParsing(); return }
            depth += 1
            let unqualified = namespaceURI?.isEmpty != false
            if depth == 1 { dictionary = unqualified && elementName == "dictionary" }
            if dictionary, elementName == "include",
               namespaceURI == "http://www.w3.org/2001/XInclude" || namespaceURI == "http://www.w3.org/2003/XInclude" {
                includesExternalSuites = true
            }
            guard dictionary, unqualified, depth == (elements.last?.depth ?? 1) + 1 else { return }

            let parent = elements.last?.name ?? "dictionary"
            let key: String
            let limit: Int
            let global: Bool
            switch (parent, elementName) {
            case ("dictionary", "suite"): (key, limit, global) = ("suites", 32, true)
            case ("suite", "command"): (key, limit, global) = ("commands", 256, true)
            case ("suite", "class"), ("suite", "class-extension"): (key, limit, global) = ("classes", 256, true)
            case ("class", "property"), ("class-extension", "property"): (key, limit, global) = ("properties", 32, false)
            case ("class", "element"), ("class-extension", "element"): (key, limit, global) = ("elements", 32, false)
            case ("command", "parameter"): (key, limit, global) = ("parameters", 32, false)
            case ("command", "direct-parameter"): (key, limit, global) = ("direct_parameter", 1, false)
            case ("direct-parameter", "type"), ("parameter", "type"), ("property", "type"):
                guard attributeDict["type"] != nil else { return }
                (key, limit, global) = ("types", 16, false)
            default: return
            }
            let peers = elements.last?.fields[key]
            let count = global ? counts[key, default: 0] : (peers?.arrayValue?.count ?? (peers == nil ? 0 : 1))
            guard count < limit, remainingBytes > 96 else { truncated = true; return }

            var fields: [String: JSONValue] = [:]
            for name in ["name", "code", "description", "plural", "extends", "type", "access"] {
                guard let raw = attributeDict[name] else { continue }
                let limit = name == "description" ? 160 : 128
                let value = anatomy.sanitized(raw)
                if value.utf8.count > limit { truncated = true }
                fields[name] = .string(anatomy.clipped(value, limit: limit))
            }
            if elementName == "parameter" { fields["optional"] = .bool(attributeDict["optional"] == "yes") }
            if key == "types", attributeDict["list"] == "yes" { fields["list"] = .bool(true) }
            guard let bytes = (try? JSONValue.object(fields).serializedData(pretty: false))?.count,
                  bytes + 96 <= remainingBytes else { truncated = true; return }
            remainingBytes -= bytes + 96
            if global { counts[key, default: 0] += 1 }
            elements.append(Element(name: elementName, key: key, depth: depth, fields: fields))
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            defer { depth -= 1 }
            guard let element = elements.last, element.depth == depth else { return }
            elements.removeLast()
            guard let parent = elements.indices.last else {
                suites.append(.object(element.fields))
                return
            }
            var fields = element.fields
            if let types = fields.removeValue(forKey: "types")?.arrayValue {
                fields["type"] = types.count == 1 ? types.first : .array(types)
            }
            if element.key == "direct_parameter" {
                elements[parent].fields[element.key] = fields["type"]
                return
            }
            let scalarType = element.key == "elements" || (element.key == "types" && fields["list"] == nil)
            let row = scalarType ? fields["type"] : .object(fields)
            guard let row else { return }
            var rows = elements[parent].fields[element.key]?.arrayValue ?? []
            rows.append(row)
            elements[parent].fields[element.key] = .array(rows)
        }
    }
}
