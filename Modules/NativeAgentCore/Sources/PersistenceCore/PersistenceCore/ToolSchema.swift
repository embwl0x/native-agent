import Foundation
// Blueprint: | `ToolSchema.swift` | Check tool schema requirements |

package enum ToolSchema {
    package static let senseViewProperties: [(String, JSONValue)] = [
        ("raw", boolSchema("Read the original view instead of its sense.")),
        ("wrong", boolSchema("Read the original view and offer sense repair after a successful read.")),
        ("why", strSchema("Optional explanation of what is wrong with the sense view.")),
    ]

    /// Admit null once, preserving constraints and composite alternatives.
    package static func nullable(_ schema: JSONValue) -> JSONValue {
        if JSONValue.null.schemaProblem(schema: schema) == nil { return schema }
        if case .object(var fields) = schema, let type = fields["type"],
           ["anyOf", "oneOf", "allOf", "not", "const"].allSatisfy({ fields[$0] == nil }) {
            var types: [JSONValue] = if case .array(let values) = type { values } else { [type] }
            if !types.contains(.string("null")) { types.append(.string("null")) }
            fields["type"] = .array(types)
            if case .array(var values)? = fields["enum"], !values.contains(.null) {
                values.append(.null)
                fields["enum"] = .array(values)
            }
            return .object(fields)
        }
        return obj([("anyOf", .array([schema, obj([("type", .string("null"))])]))])
    }

    package static func obj(_ pairs: [(String, JSONValue)]) -> JSONValue {
        var d: [String: JSONValue] = [:]
        for (k, v) in pairs { d[k] = v }
        return .object(d)
    }
    /// An owner-issued version (a row stamp, a digest) is one token: copied, never written.
    package static func versionSchema(_ desc: String) -> JSONValue {
        obj([("type", .string("string")), ("pattern", .string("^\\S+$")), ("description", .string(desc))])
    }

    package static func strSchema(_ desc: String? = nil, format: String? = nil) -> JSONValue {
        var props: [(String, JSONValue)] = [("type", .string("string"))]
        if let desc { props.append(("description", .string(desc))) }
        if let format { props.append(("format", .string(format))) }
        return obj(props)
    }
    package static func enumStringSchema(_ values: [String], _ desc: String? = nil) -> JSONValue {
        var props: [(String, JSONValue)] = [
            ("type", .string("string")),
            ("enum", .array(values.map(JSONValue.string))),
        ]
        if let desc { props.append(("description", .string(desc))) }
        return obj(props)
    }
    package static func intSchema(
        _ desc: String? = nil,
        minimum: Int? = nil,
        maximum: Int? = nil
    ) -> JSONValue {
        var props: [(String, JSONValue)] = [("type", .string("integer"))]
        if let minimum { props.append(("minimum", .int(Int64(minimum)))) }
        if let maximum { props.append(("maximum", .int(Int64(maximum)))) }
        if let desc { props.append(("description", .string(desc))) }
        return obj(props)
    }
    package static func boolSchema(_ desc: String? = nil) -> JSONValue {
        var props: [(String, JSONValue)] = [("type", .string("boolean"))]
        if let desc { props.append(("description", .string(desc))) }
        return obj(props)
    }
    package static func params(properties: [(String, JSONValue)], required: [String]) -> Data {
        let v = obj([
            ("type", .string("object")),
            ("properties", obj(properties)),
            ("required", .array(required.map { .string($0) })),
        ])
        // Literal schema constructors contain only serializable JSON values; serialization failure must not crash the turn.
        return (try? v.serializedData(pretty: false)) ?? Data("{}".utf8)
    }
}
