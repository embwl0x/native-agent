import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `HeldLine.swift` | `HeldLine`: the one writer of a set of the window's own files, draft writes in order, snapshots superseded by the newest waiting for that file, and whatever waits for a file that goes going with it; failure stays visible until saved, and whoever leaves waits for the same line (`landed`: whether there was something to write and all of it stands) |

@MainActor @Observable
final class HeldLine {
    private let files: HeldFiles
    @ObservationIgnored private var owed: [(change: HeldFiles.Change, url: URL)] = []
    @ObservationIgnored private var writing: Task<Void, Never>?

    @ObservationIgnored var drained: (() -> Void)?
    private(set) var failure: Failure?
    enum Failure { case full, other }

    init(_ files: HeldFiles) { self.files = files }

    var pending: Bool { !owed.isEmpty }
    var owing: Set<String> { Set(owed.map { $0.url.deletingPathExtension().lastPathComponent }) }

    func put(_ change: HeldFiles.Change, at url: URL, snapshot: Bool = false) {
        let firstWaiting = writing == nil ? 0 : 1, before = owed.count
        var goes = false
        if case .gone = change {
            goes = true
            let held = owed.prefix(firstWaiting), waiting = owed.dropFirst(firstWaiting)
            owed = held + waiting.filter { $0.url != url && !$0.url.path.hasPrefix(url.path + "/") }
        } else if snapshot, let index = owed.lastIndex(where: { $0.url == url }), index >= firstWaiting {
            owed.remove(at: index)
        } else if owed.count > firstWaiting, owed.last?.url == url {
            owed.removeLast()
        }
        let lighter = goes && owed.count < before
        owed.append((change, url))
        if failure == nil || lighter { write() }
    }

    @discardableResult
    func landed() async -> Bool {
        guard !owed.isEmpty else { return false }
        write()
        while let writing { await writing.value }
        return owed.isEmpty
    }

    func write() {
        guard writing == nil, !owed.isEmpty else { return }
        writing = Task {
            do {
                while let next = owed.first {
                    try await files.land(next.change, at: next.url)
                    owed.removeFirst()
                }
                failure = nil
                writing = nil
                drained?()
            } catch {
                failure = VolumeIO.isFull(error) ? .full : .other
                writing = nil
            }
        }
    }
}
