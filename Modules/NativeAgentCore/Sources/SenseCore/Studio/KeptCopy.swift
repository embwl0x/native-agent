import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `KeptCopy.swift` | The one copy of a file's bytes that leaves the app, in a folder named by those bytes: written once or cloned from a file of any size, used again only while it still holds them, and checked at the moment it is sent |

package enum KeptCopy {
    package static func write(_ bytes: Data, named name: String, in folder: URL) throws -> URL {
        let file = folder.appendingPathComponent(mark(bytes), isDirectory: true).appendingPathComponent(name)
        if (try? Data(contentsOf: file)) != bytes { try DurableFiles.writeDataAtomicDurable(bytes, to: file) }
        return file
    }

    package static func clone(_ source: URL, named name: String, in folder: URL) throws -> URL {
        let file = folder.appendingPathComponent(try mark(of: source), isDirectory: true).appendingPathComponent(name)
        if !stands(file) {
            let coming = file.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: coming) }
            try FileManager.default.copyItem(at: source.resolvingSymlinksInPath(), to: coming)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            try FileManager.default.moveItem(at: coming, to: file)
            guard stands(file) else { throw CocoaError(.fileWriteUnknown) }
        }
        return file
    }

    package static func stands(_ file: URL) -> Bool { (try? mark(of: file)) == file.deletingLastPathComponent().lastPathComponent }

    package static func sendable(_ file: URL) -> Data? {
        let folder = file.deletingLastPathComponent().lastPathComponent
        guard let held = try? Data(contentsOf: file), !held.isEmpty else { return nil }
        if folder.count == 32, folder.allSatisfy(\.isHexDigit), mark(held) != folder { return nil }
        return held
    }

    private static func mark(of file: URL) throws -> String { mark(try Data(contentsOf: file, options: .mappedIfSafe)) }
    static func mark(_ bytes: Data) -> String { String(SHA256Hex.of(bytes).prefix(32)) }
}
