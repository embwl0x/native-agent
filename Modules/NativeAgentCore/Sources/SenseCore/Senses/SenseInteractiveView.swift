import Foundation
import PersistenceCore
// Blueprint: | `SenseInteractiveView.swift` | Retained interactive view and bounded text |

/// Deliver view HTML as bytes, never a file URL; bind its sole event channel to the exact sense version.
public struct SenseInteractiveView: Codable, Sendable, Hashable {
    public var senseID: String
    public var version: Int
    public var title: String
    public var html: String

    public func isCurrent(in records: [SenseRecord]) -> Bool {
        records.contains { $0.id == senseID && $0.version == version && $0.status == .on }
    }

    public init(senseID: String, version: Int, title: String, html: String) {
        self.senseID = senseID; self.version = version; self.title = title; self.html = html
    }
}

enum SenseRetainedText {
    static func value(_ source: JSONValue) -> JSONValue {
        switch source {
        case .array(let values): return .array(values.map(value))
        case .object(let fields):
            let result = fields.filter { $0.key != "window_picture" && $0.key != "image" && $0.key != "png" }
                .mapValues(value)
            return .object(result)
        default: return source
        }
    }
}
