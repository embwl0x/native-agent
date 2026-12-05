import Foundation
// Blueprint: | `FileReadSourceMaterial.swift` | Classify readable native source material and binary descriptors |

public enum FileReadSourceMaterial {
    public static func nativeReadSupported(path: String) -> Bool {
        let path = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: path)
        return url.pathExtension.lowercased() == "pdf" || VerifiedImageRead.isImagePath(url) || !isBinary(path: path)
    }
    /// Classify by content, never extension; a UTF-8 scalar cut at the 8 KB sample boundary is not invalid.
    public static func isBinary(path: String) -> Bool {
        let path = (path as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue { return true }
        // Failed admission stays with the native error owner; opening a pipe must never wait for a writer.
        guard let handle = try? FileSystemActions.openRegularReadHandle(URL(fileURLWithPath: path)) else { return false }
        defer { try? handle.close() }
        return (try? isBinary(handle: handle)) ?? false
    }
    /// Classify the admitted descriptor without reopening its path or consuming the subsequent read.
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
