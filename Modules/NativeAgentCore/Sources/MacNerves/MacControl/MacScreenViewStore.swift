import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacScreenViewStore.swift` | Publish and resolve the latest fused Mac screen view |

/// Keep only the latest fused view: earlier ids, expired views and undrawn marks refuse rather than reinterpret addresses. Resolution grants no
/// authority; ordinary effect gates and explicit replay’s body-bound single-use capability still apply.
@MainActor
public final class MacScreenViewStore {
    public nonisolated static let shared = MacScreenViewStore()
    public enum ResolveFailure: String, Sendable, Equatable, Error {
        case noView = "no_view"
        case staleView = "stale_view"
        case viewExpired = "view_expired"
        case unknownMark = "unknown_mark"
        public var guidance: String {
            switch self {
            case .noView:
                return "no fused view has been taken yet — take a fresh mac.look, then repeat the act"
            case .staleView:
                return "that view is not the latest one — the screen may have changed; take a fresh mac.look, then repeat the act"
            case .viewExpired:
                return "that view is older than \(Int(MacLookFrameStore.ttlSeconds))s — take a fresh mac.look, then repeat the act"
            case .unknownMark:
                return "that mark number is not in the latest view's legend"
            }
        }
    }
    private var latest: MacScreenViewSnapshot?
    private let publication = LatestRead()
    private var readsInFlight = 0
    private var motionPulses: [MacPointerPosition] = []
    public nonisolated init() {}
    public func read(
        _ load: @Sendable () async -> (MacControlResult, MacScreenViewSnapshot?)
    ) async -> (value: MacControlResult, published: Bool) {
        let pulseStart = motionPulses.count
        readsInFlight += 1
        defer {
            readsInFlight -= 1
            if readsInFlight == 0 { motionPulses.removeAll() }
        }
        var published = false
        do {
            let read = try await publication.read({
                let result = await load()
                guard result.0.ok, result.1 != nil else { throw MacSnapshotUnavailable(result: result.0) }
                return result
            }) { result in
                guard let snapshot = result.1, !motionPulses.dropFirst(pulseStart).contains(where: {
                    $0.isInside(snapshot.bounds) || !(snapshot.bounds.w > 0 && snapshot.bounds.h > 0)
                }) else { return }
                latest = snapshot
                published = true
            }
            return (read.0, published)
        } catch {
            return (MacSnapshotUnavailable.result(for: error), false)
        }
    }
    public func snapshot(viewId: String) -> MacScreenViewSnapshot? {
        guard let latest, latest.viewId == viewId else { return nil }
        return latest
    }
    public func resolve(
        viewId: String,
        mark: Int,
        now: Date
    ) -> Result<MacScreenViewMark, ResolveFailure> {
        guard let latest else { return .failure(.noView) }
        guard latest.viewId == viewId else { return .failure(.staleView) }
        guard now.timeIntervalSince(latest.capturedAt) <= MacLookFrameStore.ttlSeconds else {
            return .failure(.viewExpired)
        }
        guard let hit = latest.mark(mark) else { return .failure(.unknownMark) }
        return .success(hit)
    }
    func invalidate(for activity: MacAttentionActivity) {
        guard activity.kind == .pointerMoved || activity.kind == .scrolled,
              let x = activity.pointerX, let y = activity.pointerY,
              let point = MacPointerPosition(x: x, y: y) else {
            invalidate()
            return
        }
        if let latest, point.isInside(latest.bounds) || !(latest.bounds.w > 0 && latest.bounds.h > 0) { self.latest = nil }
        if readsInFlight > 0 { motionPulses.append(point) }
    }

    public func invalidate() {
        publication.write { latest = nil }
    }

    func invalidate(viewId: String) {
        // Revoke this capture's marks. Any pending read started after the published capture.
        if latest?.viewId == viewId { latest = nil }
    }
}
