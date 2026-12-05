import Foundation
import PersistenceCore
import DeskCore
// Blueprint: | `RuntimeJSONStoresCheck.swift` | Check stored JSON shapes with owner-specific absence handling |

private enum DoctorJSONShape: Sendable {
    case object
    case array
}

private struct DoctorJSONStoreSpec: Sendable {
    let relativePath: String
    let shape: DoctorJSONShape
}

private enum DoctorJSONInspection {
    static func parseJSONFile(_ url: URL) throws -> JSONValue {
        let data = try Data(contentsOf: url)
        return try JSONValue.parse(data)
    }

    fileprivate static func value(_ value: JSONValue, matches shape: DoctorJSONShape) -> Bool {
        switch (shape, value) {
        case (.object, .object): return true
        case (.array, .array): return true
        default: return false
        }
    }

}

/// Inspect stores without creating or resetting state; each owner decides how absence begins.
public struct RuntimeJSONStoresCheck: DoctorCheck {
    public let id: String = "runtime_json_stores"
    public let title: String = "Runtime JSON Stores"
    private let root: URL

    public init(root: URL = defaultDataRoot()) {
        self.root = root
    }

    public func run() async -> CheckResult {
        var malformed: [String] = []
        var wrongShape: [String] = []
        for spec in Self.specs {
            let path = root.appendingPathComponent(spec.relativePath)
            // Each canonical owner decides how an absent store begins.
            guard FileManager.default.fileExists(atPath: path.path) else { continue }
            do {
                let value = try DoctorJSONInspection.parseJSONFile(path)
                if !DoctorJSONInspection.value(value, matches: spec.shape) {
                    wrongShape.append(spec.relativePath)
                }
            } catch {
                malformed.append(spec.relativePath)
            }
        }
        if !malformed.isEmpty || !wrongShape.isEmpty {
            let issueCount = malformed.count + wrongShape.count
            return CheckResult(source: (malformed + wrongShape).joined(separator: ", "),
                id: id,
                title: title,
                status: "fail",
                detail: "\(issueCount) runtime JSON store(s) are malformed or wrong-shaped: \((malformed + wrongShape).prefix(8).joined(separator: ", "))",
                harm: "Saved provider, consent or registry choices cannot be used."
            )
        }
        return CheckResult(
            id: id,
            title: title,
            status: "ok",
            detail: "Existing runtime JSON stores have valid top-level shapes."
        )
    }

    private static let specs: [DoctorJSONStoreSpec] = [
        .init(relativePath: "providers/active.json", shape: .object),
        .init(relativePath: "providers/surfaces.json", shape: .object),
        .init(relativePath: "clock/times.json", shape: .array),
        .init(relativePath: "notifications/push_tokens.json", shape: .object),
        .init(relativePath: "connectors/registry.json", shape: .array),
        .init(relativePath: "connectors/workspaces.json", shape: .array),
        .init(relativePath: "catalog/registry.json", shape: .array),
        .init(relativePath: "workflows/registry.json", shape: .array),
    ]
}
