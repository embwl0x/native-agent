import Foundation
// Blueprint: | `DataRootLives.swift` | Where the other lives stand beside a data root, the next one and the earlier ones, so what is fenced in this life is fenced in them |

package enum DataRootLives {
    package static func next(beside root: URL) -> URL { beside(root, ".next") }

    package static func earlier(beside root: URL) -> URL { beside(root, " Earlier") }

    private static func beside(_ root: URL, _ suffix: String) -> URL {
        let root = root.standardizedFileURL
        return root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + suffix, isDirectory: true)
    }

    package static func relativePath(_ path: String, inLivesBeside root: String) -> String? {
        let path = path.lowercased(), root = root.lowercased()
        if let inNext = NativeAgentWorkspaceRoot.relativePath(path, under: root + ".next") { return inNext }
        return NativeAgentWorkspaceRoot.relativePath(path, under: root + " earlier").map {
            $0.split(separator: "/").dropFirst().joined(separator: "/")
        }
    }
}
