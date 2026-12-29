import Foundation
// Blueprint: | `LineChunk.swift` | Read LF-delimited rows from one chunk, carrying an unfinished row to the next chunk |

struct LineChunk {
    private let bytes: Data
    private var start: Int

    init(_ bytes: Data) { self.bytes = bytes; start = bytes.startIndex }

    mutating func next(continuing row: inout Data) -> Data? {
        guard let end = bytes[start...].firstIndex(of: 10) else {
            row.append(bytes[start...])
            start = bytes.endIndex
            return nil
        }
        row.append(bytes[start..<end])
        start = end + 1
        defer { row = Data() }
        return row
    }
}
