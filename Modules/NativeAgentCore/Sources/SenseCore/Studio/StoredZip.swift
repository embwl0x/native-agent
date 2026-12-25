import Foundation
import zlib
// Blueprint: | `StoredZip.swift` | A ZIP archive of stored members written in memory, for the packages I make myself |

struct StoredZip {
    private static let day: UInt16 = 0x0021
    private var archive = Data()
    private var directory = Data()
    private var members = 0

    var count: Int { archive.count + directory.count + 22 }

    private static func word<T: FixedWidthInteger>(_ number: T, into data: inout Data) {
        var value = number.littleEndian
        withUnsafeBytes(of: &value) { unsafe data.append(contentsOf: $0) }
    }

    mutating func add(_ path: String, _ bytes: Data) {
        let name = Data(path.utf8)
        let crc = unsafe bytes.withUnsafeBytes {
            UInt32(unsafe zlib.crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(bytes.count)))
        }
        let offset = UInt32(archive.count), count = UInt32(bytes.count)
        Self.word(UInt32(0x04034b50), into: &archive)
        for value in [UInt16(20), 0x0800, 0, 0, Self.day] { Self.word(value, into: &archive) }
        Self.word(crc, into: &archive); Self.word(count, into: &archive); Self.word(count, into: &archive)
        Self.word(UInt16(name.count), into: &archive); Self.word(UInt16(0), into: &archive)
        archive.append(name); archive.append(bytes)
        Self.word(UInt32(0x02014b50), into: &directory)
        for value in [UInt16(20), 20, 0x0800, 0, 0, Self.day] { Self.word(value, into: &directory) }
        Self.word(crc, into: &directory); Self.word(count, into: &directory); Self.word(count, into: &directory)
        Self.word(UInt16(name.count), into: &directory)
        for _ in 0..<4 { Self.word(UInt16(0), into: &directory) }
        Self.word(UInt32(0), into: &directory); Self.word(offset, into: &directory); directory.append(name)
        members += 1
    }

    func closed() -> Data {
        var whole = archive
        whole.append(directory)
        Self.word(UInt32(0x06054b50), into: &whole)
        Self.word(UInt16(0), into: &whole); Self.word(UInt16(0), into: &whole)
        Self.word(UInt16(members), into: &whole); Self.word(UInt16(members), into: &whole)
        Self.word(UInt32(directory.count), into: &whole); Self.word(UInt32(archive.count), into: &whole); Self.word(UInt16(0), into: &whole)
        return whole
    }
}
