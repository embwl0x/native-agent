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
    private let face: FaceFeedSource
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var publication: Task<Void, Never>?
    @ObservationIgnored private let snapshotRead = LatestRead()

    public nonisolated init(dataRoot: URL, face: FaceFeedSource) {
        root = dataRoot
        self.face = face
        _availability = SurfaceLayoutStore.layout(dataRoot: dataRoot)
    }

    deinit { observation?.cancel() }

    public func start() {
        let root = root
        observation = Task { [weak self] in await Self.watch(root: root) { [weak self] in self } }
    }

    @discardableResult
    public func setExpanded(_ open: Bool, surface: String, block: String) async -> Result<SurfaceLayout, SurfaceLayoutFailure> {
        await ordered { [self, root] in
            let saved = await Task.detached { SurfaceLayoutStore.setExpanded(open, surface: surface, block: block, dataRoot: root) }.value
            await settle { @MainActor in
                switch saved {
                case .success(let value):
                    self.snapshotRead.write { self.replace(.available(value)) }
                case .failure(let failure):
                    SystemToastCenter.shared.push(error: failure.localizedDescription)
                    await self.readStore()
                }
                await self.post()
            }
            return saved
        }
    }

    func publish() async -> SurfaceLayoutAvailability {
        await ordered { [self] in
            await post()
            return availability
        }
    }

    private func ordered<Value: Sendable>(_ operation: @escaping @MainActor () async -> Value) async -> Value {
        let previous = publication
        return await withCheckedContinuation { continuation in
            publication = Task {
                await previous?.value
                continuation.resume(returning: await operation())
            }
        }
    }

    private func readStore() async {
        let root = root
        _ = await snapshotRead.read {
            await Task.detached { SurfaceLayoutStore.layout(dataRoot: root) }.value
        } publish: { replace($0) }
    }

    private func replace(_ next: SurfaceLayoutAvailability) {
        guard next != availability else { return }
        availability = next
        NotificationCenter.default.post(DidChange())
    }

    private func post() async {
        await face.post(LayoutFace(availability: availability), at: .layout)
    }

    private static func watch(root: URL, projection: @MainActor () -> SurfaceLayoutLive?) async {
        let events = FileChangeEvents(paths: [SurfaceLayoutStore.file(root)], emitInitial: true)
        await withTaskCancellationHandler {
            for await _ in events.stream {
                guard !Task.isCancelled, let owner = projection() else { break }
                await owner.ordered {
                    await owner.readStore()
                    await owner.post()
                }
            }
        } onCancel: { events.cancel() }
    }
}
