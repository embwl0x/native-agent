import Foundation
import NativeAgentShared
import UniformTypeIdentifiers
// Blueprint: | `FileReadSourceMaterial.swift` | Classify readable native source material and binary descriptors |

public enum FileReadSourceMaterial {
    public static func nativeReadSupported(path: String) -> Bool {
        let path = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: path)
        return kind(of: url) != nil || !isBinary(path: path)
    }

    static func kind(of file: URL) -> ThingShape.Kind? {
        if let kind = ThingShape.Kind(type: file.pathExtension) { return kind }
        guard let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .movie) || type.conforms(to: .video),
              isBinary(path: file.path) else { return nil }
        return .movie
    }
    public static func isBinary(path: String) -> Bool {
        let path = (path as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        if unsafe FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue { return true }
        guard let handle = try? FileSystemActions.openRegularReadHandle(URL(fileURLWithPath: path)) else { return false }
        defer { try? handle.close() }
        return (try? isBinary(handle: handle)) ?? false
    }
    static func isBinary(handle: FileHandle) throws -> Bool {
        let offset = try handle.offset()
        try handle.seek(toOffset: 0)
        let sample = try handle.read(upToCount: 8192) ?? Data()
        try handle.seek(toOffset: offset)
        if sample.contains(0) { return true }
        if String(data: sample, encoding: .utf8) != nil { return false }
        for cut in 1...3 where sample.count > cut {
            if String(data: sample.dropLast(cut), encoding: .utf8) != nil { return false }
        }
        return true
    }
}
