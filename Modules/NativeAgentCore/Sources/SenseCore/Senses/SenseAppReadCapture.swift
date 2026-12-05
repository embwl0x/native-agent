import Synchronization
import Foundation
import PersistenceCore
// Blueprint: | `SenseAppReadCapture.swift` | Call-owned capture of sense reads and their provenance |

/// Reuse the app read's frozen, redacted AX and recognized text; senses receive neither pixels nor a new capture.
public final class SenseAppReadCapture: Sendable {
    private let trees = Mutex<[String: JSONValue]>([:])
    private let requestedBundle: String?
    public init(bundleID: String? = nil) {
        requestedBundle = bundleID
        if let bundleID {
            trees.withLock { $0[bundleID] = .object(["app_bundle_id": .string(bundleID), "nodes": .array([])]) }
        }
    }
    public func record(bundleID: String, tree: JSONValue) {
        trees.withLock { $0[bundleID] = SenseRetainedText.value(tree) }
    }
    public func tree(bundleID: String) -> JSONValue? {
        trees.withLock { $0[bundleID] }
    }
    public func augment(bundleID: String, fields: [String: JSONValue]) {
        trees.withLock { trees in
            guard case .object(var tree)? = trees[bundleID] else { return }
            tree.merge(fields) { _, new in new }
            trees[bundleID] = SenseRetainedText.value(.object(tree))
        }
    }
    public func discardWindowText() {
        trees.withLock { trees in
            for (bundle, value) in trees {
                guard case .object(var tree) = value else { continue }
                tree.removeValue(forKey: "recognized_text")
                tree.removeValue(forKey: "recognized_text_body")
                tree["window_text_unavailable_reason"] = .string("""
                    The app window changed before its recognized text could be retained; read the app and reject that view again.
                    """)
                trees[bundle] = .object(tree)
            }
        }
    }
    public func appendFrame(nodes: [JSONValue], truncated: Bool) {
        trees.withLock { trees in
            guard let bundle = requestedBundle, case .object(var tree)? = trees[bundle] else { return }
            let previous: [JSONValue] = if case .array(let values)? = tree["nodes"] { values } else { [] }
            tree["nodes"] = .array(previous + nodes)
            tree["truncated"] = .bool(truncated || tree["truncated"] == .bool(true))
            tree["source"] = .string("retained document accessibility frames")
            trees[bundle] = .object(tree)
        }
    }
}
