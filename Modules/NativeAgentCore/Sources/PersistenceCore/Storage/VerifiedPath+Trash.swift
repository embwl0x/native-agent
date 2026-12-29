import Darwin
import Foundation
// Blueprint: | `VerifiedPath+Trash.swift` | The exact entry macOS moved to Trash and its identity across a rename, checked without following the final link |

extension VerifiedPath {
    package struct Trashed: Sendable {
        package let path: String?
        package let identity: String?
    }

    package static func identity(_ info: stat) -> String {
        let born = info.st_birthtimespec
        return "\(info.st_dev):\(info.st_ino):\(info.st_gen):\(born.tv_sec):\(born.tv_nsec)"
    }

    package static func identity(at url: URL) throws -> String? {
        try entryMetadata(url).map { identity($0) }
    }

    package static func trash(_ entry: URL) throws -> Trashed {
        guard let item = try identity(at: entry) else { throw Failure.notFound }
        var destination: NSURL?
        try unsafe FileManager.default.trashItem(at: entry, resultingItemURL: &destination)
        guard let path = destination?.path, (try? identity(at: URL(fileURLWithPath: path))) == item else {
            return Trashed(path: destination?.path, identity: nil)
        }
        return Trashed(path: path, identity: item)
    }
}
