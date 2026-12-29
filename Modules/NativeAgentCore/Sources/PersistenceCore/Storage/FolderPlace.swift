import CoreServices
import Foundation
import NativeAgentShared
import Synchronization
// Blueprint: | `FolderPlace.swift` | `FolderPlace`: how far a folder's own files have moved, counted by one event stream and by its owner's writes; a held value is current while its place is; a folder that cannot be watched is always read again |

package final class FolderPlace: Sendable {
    private static let folders = Mutex<[String: FolderPlace]>([:])
    private let name: String
    private let apart: Set<String>
    private let counts = Mutex<[String: UInt64]>([:])
    private let watched = Atomic(false)

    package static func at(_ folder: URL, apart: Set<String> = []) -> FolderPlace {
        folders.withLock { folders in
            if let known = folders[folder.path] { return known }
            let place = FolderPlace(folder, apart: apart)
            place.watch(folder)
            folders[folder.path] = place
            return place
        }
    }

    private init(_ folder: URL, apart: Set<String>) {
        name = folder.lastPathComponent
        self.apart = apart
    }

    package func now(_ file: String? = nil) -> UInt64 {
        watched.load(ordering: .acquiring) ? counts.withLock { $0[file ?? "", default: 0] } : moved(file)
    }

    @discardableResult
    package func moved(_ file: String? = nil) -> UInt64 {
        counts.withLock { counts in
            counts[file ?? "", default: 0] += 1
            return counts[file ?? ""]!
        }
    }

    private func moved(at path: String, lost: Bool) {
        guard !lost, let folder = path.range(of: "/" + name + "/", options: .backwards) else {
            moved()
            for file in apart { moved(file) }
            return
        }
        let file = String(path[folder.upperBound...])
        if file.hasPrefix(".") { return }
        moved(apart.contains(file) ? file : nil)
    }

    private func watch(_ folder: URL) {
        var context = unsafe FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)
        let options = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
            | kFSEventStreamCreateFlagNoDefer)
        let stream = unsafe FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
            let paths: UnsafeMutableRawPointer? = unsafe paths
            guard let info = unsafe info, let paths = unsafe paths else { return }
            let place = unsafe Unmanaged<FolderPlace>.fromOpaque(info).takeUnretainedValue()
            let names = unsafe UnsafeBufferPointer(start: paths.assumingMemoryBound(to: UnsafePointer<CChar>.self), count: count)
            let marks = unsafe UnsafeBufferPointer(start: flags, count: count)
            let lost = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
                | kFSEventStreamEventFlagUnmount)
            for unsafe (name, mark) in unsafe zip(names, marks) {
                place.moved(at: unsafe String(cString: name), lost: mark & lost != 0)
            }
        }, &context, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0, options)
        guard let stream = unsafe stream else {
            nativeLog("FolderPlace: %@ cannot be watched; it is read again each time", name)
            return
        }
        unsafe FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "NativeAgent.FolderPlace." + name, qos: .userInitiated))
        guard unsafe FSEventStreamStart(stream) else {
            unsafe FSEventStreamInvalidate(stream)
            unsafe FSEventStreamRelease(stream)
            nativeLog("FolderPlace: %@ cannot be watched; it is read again each time", name)
            return
        }
        watched.store(true, ordering: .releasing)
    }
}
