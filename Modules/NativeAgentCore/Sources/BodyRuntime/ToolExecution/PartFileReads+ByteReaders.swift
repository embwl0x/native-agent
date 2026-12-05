import Foundation
import PersistenceCore
import SenseCore
// Blueprint: | `PartFileReads+ByteReaders.swift` | MIME and name reads under the text budget |

extension PartFileReads {
    static func mime(_ url: URL, _ arguments: [String: JSONValue], readPaths: [String], permissions: Set<PartReachGrant>, dataRoot: URL) throws -> JSONValue {
        let budget = try textBudget(arguments)
        do { return try PartMIMERead.read(url, maxTextBytes: budget, readPaths: readPaths, permissions: permissions, dataRoot: dataRoot) }
        catch {
            guard let path = (error as NSError).userInfo[NSFilePathErrorKey] as? String else { throw error }
            throw reading(URL(fileURLWithPath: path), error)
        }
    }

    static func names(_ url: URL, _ arguments: [String: JSONValue]) throws -> JSONValue {
        guard Set(arguments.keys) == ["path"] else { throw SenseFailure(code: "bad_input", message: "files.names takes {path}.") }
        do { return .object(["names": .array(try FileManager.default.contentsOfDirectory(atPath: url.path).sorted().map { .string($0) })]) }
        catch { throw reading(url, error) }
    }

    private static func textBudget(_ arguments: [String: JSONValue]) throws -> Int {
        guard Set(arguments.keys).isSubset(of: ["path", "max_text_bytes"]) else {
            throw SenseFailure(code: "bad_input", message: "files.mime takes {path, max_text_bytes?}.")
        }
        guard let given = arguments["max_text_bytes"] else { return 1 << 20 }
        guard case .int(let bytes) = given, (1024...(16 << 20)).contains(Int(bytes)) else {
            throw SenseFailure(code: "bad_input", message: "max_text_bytes is a whole number from 1024 through 16777216.")
        }
        return Int(bytes)
    }
}
