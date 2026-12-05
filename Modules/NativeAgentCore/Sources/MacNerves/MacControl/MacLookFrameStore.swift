import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacLookFrameStore.swift` | Publish, resolve and expire Mac look frames by source |

/// One slot per source keeps only the latest look addressable; frames expire after 180 seconds. Handles supply identity, never motor authority; expired frames
/// refuse without a resident timer.
@MainActor
public final class MacLookFrameStore {
    public nonisolated static let shared = MacLookFrameStore()
    public nonisolated static let ttlSeconds: TimeInterval = 180
    public enum ResolveFailure: String, Sendable, Equatable, Error {
        case noFrame = "no_frame"
        case staleFrame = "stale_frame"
        case frameExpired = "frame_expired"
        case unknownHandle = "unknown_handle"
        public var guidance: String {
            switch self {
            case .noFrame:
                return "No screen frame exists. Use mac.look."
            case .staleFrame:
                return "That frame is stale. Use the latest frame_id and handles returned by the previous action, or mac.look if none were returned."
            case .frameExpired:
                return "That frame is older than \(Int(MacLookFrameStore.ttlSeconds))s. Use mac.look."
            case .unknownHandle:
                return "That handle is absent from the latest frame. Use a handle from its controls or inspect with mac.look."
            }
        }
    }

    private var latestBySource: [String: MacLookFrame] = [:]
    private func latest(context: MacOperationContext) -> MacLookFrame? { latestBySource[context.frameSource] }
    private var publications: [String: LatestRead] = [:]
    public nonisolated init() {}
    private func publication(for source: String) -> LatestRead {
        if let read = publications[source] { return read }
        let read = LatestRead()
        publications[source] = read
        return read
    }
    public func read(
        context: MacOperationContext, _ load: @Sendable () async -> (MacControlResult, MacLookFrame?)) async -> MacControlResult {
        let source = context.frameSource
        var published = false
        do {
            let result = try await publication(for: source).read({
                let result = await load()
                guard result.0.ok, result.1 != nil else { throw MacSnapshotUnavailable(result: result.0) }
                return result
            }) { result in
                if let frame = result.1 { latestBySource[source] = frame; published = true }
            }
            guard published else {
                return MacControlResult(ok: false, action: result.0.action,
                    output: .object([
                        "frame_id": .null, "frame_current": .bool(false),
                        "message": .string("This look was superseded or invalidated while in flight. Take a fresh look before acting."),
                    ]), error: "look_capture_superseded", durationMs: result.0.durationMs)
            }
            return result.0
        } catch { return MacSnapshotUnavailable.result(for: error) }
    }
    public func record(_ frame: MacLookFrame, context: MacOperationContext) {
        let source = context.frameSource
        publication(for: source).write { latestBySource[source] = frame }
    }
    func discard(frameId: String) {
        guard let source = latestBySource.first(where: { $0.value.frameId == frameId })?.key else { return }
        publication(for: source).write { latestBySource[source] = nil }
    }
    public func latestFrameId(context: MacOperationContext) -> String? { latest(context: context)?.frameId }
    public func frame(frameId: String, context: MacOperationContext) -> MacLookFrame? {
        if let held = context.batchFrames?[frameId] { return held }
        return latestBySource.values.first { $0.frameId == frameId }
    }
    public func resolve(
        handle: String,
        frameId: String,
        now: Date,
        context: MacOperationContext
    ) -> Result<MacLookFrameEntry, ResolveFailure> {
        guard !latestBySource.isEmpty || context.batchFrames?.isEmpty == false else { return .failure(.noFrame) }
        guard let latest = frame(frameId: frameId, context: context) else { return .failure(.staleFrame) }
        guard now.timeIntervalSince(latest.capturedAt) <= Self.ttlSeconds else {
            return .failure(.frameExpired)
        }
        guard let entry = latest.entries[handle] else { return .failure(.unknownHandle) }
        return .success(entry)
    }
    public func invalidate() {
        for read in publications.values { read.write {} }
        latestBySource = [:]
    }
}
