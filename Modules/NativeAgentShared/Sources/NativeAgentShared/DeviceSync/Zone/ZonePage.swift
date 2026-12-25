import Foundation
// Blueprint: | `ZonePage.swift` | One of the agent's pages as it lies in the zone: its id beside its snapshot, packed, so a page a phone already holds is never opened again |

public struct ZonePage: Codable, Sendable {
    public let id: String
    let bytes: Int
    let packed: Data

    public init(_ id: String, _ snapshot: PartFaceSnapshot) throws {
        let open = Data(try ZoneThing.text(snapshot).utf8)
        try Self.fits(open.count)
        self.id = id
        bytes = open.count
        packed = try NAMobileSnapshotStatusCodec.zlibCompress(open)
    }

    public func snapshot() throws -> PartFaceSnapshot {
        try Self.fits(bytes)
        return try JSONDecoder().decode(PartFaceSnapshot.self, from: NAMobileSnapshotStatusCodec.zlibDecompress(packed, expectedByteCount: bytes))
    }

    private static func fits(_ bytes: Int) throws {
        guard (0...NAMobileSnapshotStatusCodec.maximumUncompressedBytes).contains(bytes) else {
            throw DeviceSyncError.payloadTooLarge(actualBytes: bytes, maximumBytes: NAMobileSnapshotStatusCodec.maximumUncompressedBytes)
        }
    }
}
