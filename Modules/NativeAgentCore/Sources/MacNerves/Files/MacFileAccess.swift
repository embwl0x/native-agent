import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
import Darwin
import AppKit
import Carbon
import OSAKit
import os

// Blueprint: | `MacFileAccess.swift` | `FileBytes`, `MacFileText`: Checked regular-file IO and lossless bounded text windows |

public final class FileBytes: Sendable {
    public enum CheckedRead<Value: Sendable>: Sendable {
        case present(Value)
        case absent
        case unavailable(any Error)
    }

    public init() {}
    public func readData(at url: URL, maxBytes: Int, fromEnd: Bool = false) throws -> Data {
        let handle = try regularFileHandle(at: url, writing: false)
        defer { try? handle.close() }
        if fromEnd {
            let end = try handle.seekToEnd()
            try handle.seek(toOffset: end - min(end, UInt64(max(0, maxBytes))))
        }
        return try handle.read(upToCount: max(0, maxBytes)) ?? Data()
    }
    private func regularFileHandle(at url: URL, writing: Bool) throws -> FileHandle {
        let flags = writing ? O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW : O_RDONLY
        let fd = unsafe Darwin.open(url.path, flags | O_NONBLOCK | O_CLOEXEC, 0o666)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var metadata = stat()
        guard unsafe fstat(fd, &metadata) == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            Darwin.close(fd)
            throw POSIXError(code)
        }
        guard metadata.st_mode & S_IFMT == S_IFREG else {
            Darwin.close(fd)
            throw CocoaError(.fileReadUnsupportedScheme, userInfo: [
                NSLocalizedDescriptionKey: "I can only read or append to a regular file.",
            ])
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    public func writeData(_ data: Data, to url: URL, append: Bool) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if append {
            let handle = try regularFileHandle(at: url, writing: true)
            try handle.write(contentsOf: data)
            try handle.close()
        } else {
            try data.write(to: url, options: .atomic)
        }
    }

    func appendByReplacing(_ data: Data, at url: URL) throws {
        let parent = try VerifiedPath.openParent(of: url, createIntermediates: true)
        defer { parent.release() }
        let source: FileHandle?
        do {
            let fd = try VerifiedPath.openFinal(parent, flags: O_RDONLY | O_NONBLOCK)
            source = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        } catch VerifiedPath.Failure.notFound {
            source = nil
        }
        defer { try? source?.close() }
        var original = stat()
        if let source {
            guard unsafe fstat(source.fileDescriptor, &original) == 0 else { throw VerifiedPath.Failure.posix(errno) }
            guard original.st_mode & S_IFMT == S_IFREG, original.st_nlink == 1 else {
                throw CocoaError(.fileWriteNoPermission, userInfo: [
                    NSLocalizedDescriptionKey: "Append requires a regular file without hard links.",
                ])
            }
        }

        let temporaryName = ".nativeagent-\(UUID().uuidString).tmp"
        let temporaryFD = unsafe openat(parent.fd, temporaryName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                                 source == nil ? 0o666 : 0o600)
        guard temporaryFD >= 0 else { throw VerifiedPath.Failure.posix(errno) }
        defer { _ = unsafe unlinkat(parent.fd, temporaryName, 0) }
        let staged = FileHandle(fileDescriptor: temporaryFD, closeOnDealloc: true)
        defer { try? staged.close() }
        if let source {
            while let chunk = try source.read(upToCount: 65_536), !chunk.isEmpty {
                try Task.checkCancellation()
                try staged.write(contentsOf: chunk)
            }
        }
        try staged.write(contentsOf: data)
        if source != nil, fchmod(temporaryFD, original.st_mode & 0o777) != 0 { throw VerifiedPath.Failure.posix(errno) }
        try staged.close()
        try Task.checkCancellation()

        if source != nil {
            var current = stat()
            guard unsafe fstatat(parent.fd, parent.name, &current, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw VerifiedPath.Failure.posix(errno)
            }
            guard current.st_nlink == 1, PhysiologySelfWriteRegistry.FileGeneration.from(current)
                == PhysiologySelfWriteRegistry.FileGeneration.from(original) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "The file changed during append."])
            }
        }
        let flags = source == nil ? UInt32(RENAME_EXCL) : 0
        guard unsafe renameatx_np(parent.fd, temporaryName, parent.fd, parent.name, flags) == 0 else {
            throw VerifiedPath.Failure.posix(errno)
        }
    }

    public func listDirectory(at url: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [])
    }
    public func moveItem(from src: URL, to dst: URL) throws {
        func entry(_ url: URL) -> URL {
            url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent)
        }
        try VerifiedPath.transfer(from: entry(src), to: entry(dst), copy: false, overwrite: false)
    }
    public func trashItem(at url: URL) throws {
        var resulting: NSURL? = nil
        try unsafe FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
    }
    public func entry(at url: URL) -> CheckedRead<Void> {
        checkedRead {
            var metadata = stat()
            guard unsafe lstat(url.path, &metadata) == 0 else {
                let code = errno
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
        }
    }

    public func readbackData(at url: URL, maxBytes: Int, fromEnd: Bool) -> CheckedRead<Data> {
        checkedRead { try readData(at: url, maxBytes: maxBytes, fromEnd: fromEnd) }
    }

    private func checkedRead<Value: Sendable>(_ read: () throws -> Value) -> CheckedRead<Value> {
        do {
            return .present(try read())
        } catch {
            let cause = error as NSError
            if cause.domain == NSPOSIXErrorDomain, cause.code == Int(POSIXErrorCode.ENOENT.rawValue) {
                return .absent
            }
            return .unavailable(error)
        }
    }
}

enum MacFileText {
    struct Window {
        let data: Data
        let content: String
        let encoding: String
        let encodingSource: String
        let truncated: Bool
    }

    static func sampleLimit(for maxBytes: Int) -> Int { max(4_096, maxBytes) + 8 }

    static func window(_ probe: Data, maxBytes: Int) -> Window? {
        let sampleLimit = sampleLimit(for: maxBytes)
        let sampleCut = probe.count > sampleLimit
        var sample = Data(probe.prefix(sampleLimit))
        let encoding: String.Encoding
        let source: String
        let bomBytes: Int
        if sample.starts(with: [0xff, 0xfe, 0, 0]) {
            encoding = .utf32LittleEndian; source = "bom"; bomBytes = 4
        } else if sample.starts(with: [0, 0, 0xfe, 0xff]) {
            encoding = .utf32BigEndian; source = "bom"; bomBytes = 4
        } else if sample.starts(with: [0xff, 0xfe]) {
            encoding = .utf16LittleEndian; source = "bom"; bomBytes = 2
        } else if sample.starts(with: [0xfe, 0xff]) {
            encoding = .utf16BigEndian; source = "bom"; bomBytes = 2
        } else if sample.starts(with: [0xef, 0xbb, 0xbf]) {
            encoding = .utf8; source = "bom"; bomBytes = 3
        } else {
            let utf8End = sampleCut ? completeUTF8End(sample) : sample.count
            if String(data: sample.prefix(utf8End), encoding: .utf8) != nil {
                encoding = .utf8; source = "utf8_validation"; bomBytes = 0
                sample = Data(sample.prefix(utf8End))
            } else {
                var lossy = ObjCBool(false)
                let detected = unsafe NSString.stringEncoding(for: sample,
                    encodingOptions: [.allowLossyKey: false],
                    convertedString: nil, usedLossyConversion: &lossy)
                guard detected != 0, !lossy.boolValue else { return nil }
                encoding = String.Encoding(rawValue: detected)
                source = "detected"; bomBytes = 0
            }
        }
        let payload = Data(sample.dropFirst(bomBytes))
        let unicodeEncodings: [String.Encoding] = [.utf8, .utf16LittleEndian, .utf16BigEndian,
                                                 .utf32LittleEndian, .utf32BigEndian]
        let unicode = unicodeEncodings.contains(encoding)
        var validSample: Data? = nil
        for dropped in 0...(sampleCut && unicode ? min(3, payload.count) : 0) {
            let candidate = Data(payload.dropLast(dropped))
            if String(data: candidate, encoding: encoding) != nil {
                validSample = candidate
                break
            }
        }
        guard let validSample else { return nil }
        let keptBOM = min(maxBytes, bomBytes)
        if keptBOM < bomBytes {
            return Window(data: Data(), content: "", encoding: name(encoding),
                encodingSource: source, truncated: !probe.isEmpty)
        }
        let cap = min(max(0, maxBytes - bomBytes), validSample.count)
        for dropped in 0...min(8, cap) {
            let count = cap - dropped
            guard let content = String(data: validSample.prefix(count), encoding: encoding) else { continue }
            let bytes = Data(sample.prefix(bomBytes + count))
            return Window(data: bytes, content: content, encoding: name(encoding),
                encodingSource: source, truncated: probe.count > bytes.count)
        }
        return nil
    }

    private static func name(_ encoding: String.Encoding) -> String {
        switch encoding {
        case .utf8: "utf-8"
        case .utf16LittleEndian: "utf-16le"
        case .utf16BigEndian: "utf-16be"
        case .utf32LittleEndian: "utf-32le"
        case .utf32BigEndian: "utf-32be"
        case .isoLatin1: "iso-8859-1"
        case .windowsCP1252: "windows-1252"
        default: String.localizedName(of: encoding)
        }
    }

    static func completeUTF8End(_ data: Data) -> Int {
        let tail = Array(data.suffix(3))
        for index in tail.indices {
            let width: Int
            switch tail[index] {
            case 0xc2...0xdf: width = 2
            case 0xe0...0xef: width = 3
            case 0xf0...0xf4: width = 4
            default: continue
            }
            let count = tail.count - index
            guard count < width, tail.dropFirst(index + 1).allSatisfy({ (0x80...0xbf).contains($0) }) else { continue }
            if count > 1 {
                let second = tail[index + 1]
                if (tail[index] == 0xe0 && second < 0xa0) || (tail[index] == 0xed && second > 0x9f)
                    || (tail[index] == 0xf0 && second < 0x90) || (tail[index] == 0xf4 && second > 0x8f) { continue }
            }
            return data.count - count
        }
        return data.count
    }
}
