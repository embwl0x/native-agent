import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AttentionNotebook.swift` | Read the attention notebook and merge changes under lock |

public enum AttentionNotebook {
    static func url(_ dataRoot: URL) -> URL { dataRoot.appendingPathComponent("attention/notebook.json") }

    /// What the notebook holds; absent is empty. Unreadable bytes are a failure the caller reports.
    public static func read(dataRoot: URL) throws -> [String: JSONValue] {
        let data: Data
        do { data = try Data(contentsOf: url(dataRoot)) } catch CocoaError.fileReadNoSuchFile { return [:] }
        guard case .object(let notebook) = try JSONValue.parse(data) else {
            throw PersistenceCoreError.ioFailure("The turn program's notebook is not a JSON object: \(url(dataRoot).path)")
        }
        return notebook
    }

    static func write(_ set: [String: JSONValue], dataRoot: URL) async throws {
        let snapshot = try read(dataRoot: dataRoot)
        if set.allSatisfy({ key, value in snapshot[key] == (value == .null ? nil : value) }) { return }
        let target = url(dataRoot).standardizedFileURL
        try await SwiftNativePersistenceCore.withFileLock(target) {
            let before = try read(dataRoot: dataRoot)
            var notebook = before
            for (key, value) in set { notebook[key] = value == .null ? nil : value }
            guard notebook != before else { return }
            try SwiftNativePersistenceCore.writeDataAtomicDurable(Data(try JSONValue.object(notebook).serialize(pretty: false).utf8), to: target)
        }
    }
}
