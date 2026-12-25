import Darwin
import Foundation
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `TranscriptFile.swift` | `TranscriptFile`: one saved conversation's file as it was opened, one descriptor for each file on disk however many readings hold its rows, kept open so a row is read from the bytes it was found in after the file is replaced. A file is only ever added to; one that something else wrote over refuses the row, and the next reading starts anew |

final class TranscriptFile: Sendable {
    struct Place: Sendable {
        let range: Range<Int>
        let print: UInt64

        init(_ bytes: Data, at range: Range<Int>) {
            self.range = range
            print = Self.print(of: bytes)
        }

        fileprivate func holds(_ bytes: Data) -> Bool { bytes.count == range.count && Self.print(of: bytes) == print }

        private static func print(of bytes: Data) -> UInt64 {
            var print = UInt64(bytes.count)
            func mix(_ word: UInt64) { print = ((print << 5 | print >> 59) ^ word) &* 0x9E37_79B9_7F4A_7C15 }
            unsafe bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                var offset = 0
                while offset + 8 <= raw.count {
                    mix(unsafe raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                    offset += 8
                }
                var last: UInt64 = 0
                while offset < raw.count {
                    last = last << 8 | UInt64(unsafe raw[offset])
                    offset += 1
                }
                mix(last)
            }
            return print
        }
    }

    private struct Key: Hashable {
        let device: dev_t
        let node: ino_t
    }

    private struct Opened {
        let id: ObjectIdentifier
        weak var file: TranscriptFile?
    }

    final class Openings: Sendable {
        private let rows = Atomic<Int>(0)
        private let bytes = Atomic<Int>(0)

        var now: (rows: Int, bytes: Int) { (rows: rows.load(ordering: .relaxed), bytes: bytes.load(ordering: .relaxed)) }

        fileprivate func count(_ opened: Int) {
            rows.add(1, ordering: .relaxed)
            bytes.add(opened, ordering: .relaxed)
        }
    }

    static let heldBytes = 32 * 1024
    private static let files = Mutex<[Key: Opened]>([:])

    private let descriptor: Int32
    private let key: Key
    private let over = Atomic<Bool>(false)
    private let laid = Atomic<Int>(0)
    let opened = Openings()

    var isOver: Bool { over.load(ordering: .acquiring) }
    var laidBytes: Int { laid.load(ordering: .relaxed) }

    private init(_ handle: FileHandle, _ key: Key) throws {
        descriptor = fcntl(handle.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        self.key = key
    }

    deinit {
        let key = key, id = ObjectIdentifier(self)
        Self.files.withLock { if $0[key]?.id == id { $0[key] = nil } }
        close(descriptor)
    }

    static func of(_ handle: FileHandle, _ info: stat) throws -> TranscriptFile {
        let key = Key(device: info.st_dev, node: info.st_ino)
        if let held = files.withLock({ $0[key]?.file }), !held.isOver { return held }
        let fresh = try TranscriptFile(handle, key)
        let (file, other) = files.withLock { files -> (TranscriptFile, TranscriptFile?) in
            let held = files[key]?.file
            if let held, !held.isOver { return (held, fresh) }
            files[key] = Opened(id: ObjectIdentifier(fresh), file: fresh)
            return (fresh, held)
        }
        return withExtendedLifetime(other) { file }
    }

    func lay(_ bytes: Int) {
        let step = 1 << 20, now = laid.add(bytes, ordering: .relaxed)
        if now.newValue / step > now.oldValue / step { StandingTranscripts.weigh() }
    }

    func open(_ places: [Place]) throws -> [Data] {
        let lines = try places.map { place in
            guard let bytes = held(place) else {
                over.store(true, ordering: .releasing)
                throw PersistenceCoreError.ioFailure("A saved line of this conversation is not the one that was read: its file was written over by something else.")
            }
            return bytes
        }
        opened.count(lines.reduce(0) { $0 + $1.count })
        return lines
    }

    func held(_ place: Place) -> Data? {
        (try? bytes(in: place.range)).flatMap { place.holds($0) ? $0 : nil }
    }

    func bytes(in range: Range<Int>) throws -> Data {
        var data = Data(count: range.count), filled = 0
        while filled < range.count {
            let start = filled
            let count = unsafe data.withUnsafeMutableBytes { unsafe pread(descriptor, $0.baseAddress! + start, $0.count - start, off_t(range.lowerBound + start)) }
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            guard count > 0 else { throw CocoaError(.fileReadCorruptFile) }
            filled += count
        }
        return data
    }
}
