import Foundation
import NativeAgentShared
import NativeAgentCore
import Observation
import PersistenceCore
// Blueprint: | `SurfaceLayoutLive.swift` | Observe and publish live layout snapshots through LatestRead |

@MainActor @Observable
public final class SurfaceLayoutLive {
    struct DidChange: BodySignal {}
    public private(set) var availability: SurfaceLayoutAvailability
    public var layout: SurfaceLayout? { availability.value }
    private let root: URL
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private let snapshotRead = LatestRead()

    public nonisolated init(dataRoot: URL) {
        root = dataRoot
        _availability = SurfaceLayoutStore.layout(dataRoot: dataRoot)
    }

    deinit { observation?.cancel() }

    /// Each engine root starts its existing layout watch once, independent of windows.
    public func start() {
        let root = root
        observation = Task { [weak self] in await Self.watch(root: root) { [weak self] in self } }
    }

    @discardableResult
    public func setExpanded(_ open: Bool, surface: String, block: String) async -> Result<SurfaceLayout, SurfaceLayoutFailure> {
        let root = root
        let saved = await Task.detached { SurfaceLayoutStore.setExpanded(open, surface: surface, block: block, dataRoot: root) }.value
        switch saved {
        case .success(let value):
            snapshotRead.write {
                availability = .available(value)
                NotificationCenter.default.post(DidChange())
            }
        case .failure(let failure):
            SystemToastCenter.shared.push(error: failure.localizedDescription)
            await snapshotRead.read {
                await Task.detached { SurfaceLayoutStore.layout(dataRoot: root) }.value
            } publish: {
                availability = $0
                NotificationCenter.default.post(DidChange())
            }
        }
        return saved
    }

    private static func watch(root: URL, projection: @MainActor () -> SurfaceLayoutLive?) async {
        let events = FileChangeEvents(paths: [SurfaceLayoutStore.file(root)], emitInitial: true)
        await withTaskCancellationHandler {
            for await _ in events.stream {
                guard let owner = projection() else { break }
                await owner.snapshotRead.read {
                    await Task.detached { SurfaceLayoutStore.layout(dataRoot: root) }.value
                } publish: { next in
                    if next != owner.availability {
                        owner.availability = next
                        NotificationCenter.default.post(DidChange())
                    }
                }
            }
        } onCancel: { events.cancel() }
    }
}
