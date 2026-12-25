import AppKit
import Foundation
import NativeAgentCore
// Blueprint: | `MacPointMark.swift` | `MacPointMark`: where the agent points, resolved by reads alone from a look's handle or image point, an item of the Dock as itself; what is no longer certain refuses |

public struct MacPointMark: Sendable, Equatable {
    public enum Place: Sendable, Equatable {
        case handle(String)
        case image(x: Double, y: Double)
    }

    public struct Refusal: Error, Sendable, Equatable {
        public let code: String
        public let reason: String
    }

    public static let pointSide = 44.0

    public let frame: MacAXFrame
    public let role: String?
    public let label: String?
    public let app: String?
    public let pid: Int32?

    @concurrent public static func resolve(_ place: Place, frameId: String, turn: Turn,
                                           context: MacOperationContext) async -> Result<MacPointMark, Refusal> {
        switch place {
        case .handle(let handle): return await resolve(handle: handle, frameId: frameId, context: context)
        case .image(let x, let y): return resolve(imageX: x, imageY: y, frameId: frameId, turn: turn, context: context)
        }
    }

    private static let ownWindow = Refusal(code: "self_inspection_unsupported",
        reason: "That place is NativeAgent's own window; I ring only other apps' windows.")
    private static let secret = Refusal(code: "secret_target",
        reason: "That is a secret field; I don't ring secret fields. Say where it is in words.")

    private static func resolve(handle: String, frameId: String, context: MacOperationContext) async -> Result<MacPointMark, Refusal> {
        let store = MacLookFrameStore.shared
        let entry: MacLookFrameEntry
        switch await store.resolve(handle: handle, frameId: frameId, now: Date(), context: context) {
        case .failure(let failure): return .failure(Refusal(code: failure.rawValue, reason: failure.guidance))
        case .success(let hit): entry = hit
        }
        guard !entry.secret, !MacActClosedLoop.isSecureField(role: entry.role) else { return .failure(secret) }
        guard let look = await store.frame(frameId: frameId, context: context), let pid = look.pid else {
            return .failure(Refusal(code: MacLookFrameStore.ResolveFailure.noFrame.rawValue,
                reason: "That look recorded no app process to anchor the ring to; look again."))
        }
        guard !PersonOnlyWindows.isOwnProcess(pid) else { return .failure(ownWindow) }
        guard let rect = entry.frame, rect.w > 0, rect.h > 0, [rect.x, rect.y, rect.w, rect.h].allSatisfy(\.isFinite) else {
            return .failure(Refusal(code: "target_unplaced", reason: "That control had no place on screen in the look; look again."))
        }
        let x = rect.x + rect.w / 2, y = rect.y + rect.h / 2
        guard MacAppActGate.pointPID(x: x, y: y) == pid,
              let hit = MacPointerSight.element(x: x, y: y, pid: pid, readingValue: false, context: context), !hit.secure,
              let place = hit.frame, inside(place, rect) else {
            return .failure(Refusal(code: "window_drifted",
                reason: "That control moved, changed or is covered since the look; look again."))
        }
        return .success(MacPointMark(frame: rect, role: entry.role, label: entry.label, app: look.appName, pid: pid))
    }

    private static func resolve(imageX: Double, imageY: Double, frameId: String, turn: Turn,
                                context: MacOperationContext) -> Result<MacPointMark, Refusal> {
        guard let held = MacImageFrames.frame(frameId, turn: turn) else {
            return .failure(Refusal(code: "unknown_image", reason: """
                I don't hold image \(frameId) (only this session's last few are kept); look again with pixels and point into that.
                """))
        }
        guard let point = held.geometry.screenPoint(imageX: imageX, imageY: imageY) else {
            return .failure(Refusal(code: "point_outside_image", reason: "That point is outside image \(held.id); give a point in its pixels."))
        }
        guard let capture = held.geometry.capture else {
            return .failure(Refusal(code: MacLookFrameStore.ResolveFailure.staleFrame.rawValue,
                reason: "That image has no capture identity; look again with pixels:true."))
        }
        if let shown = capture.docked?.first(where: { point.isInside($0.frame) }) {
            do {
                let item = try MacDockItems.now(shown, context: context)
                return .success(MacPointMark(frame: item.shown.frame, role: "AXDockItem", label: shown.title, app: "Dock",
                    pid: MacAppActGate.pointPID(x: item.shown.x + item.shown.w / 2, y: item.shown.y + item.shown.h / 2)))
            } catch { return .failure(Refusal(code: error.code, reason: error.reason)) }
        }
        if let drift = capture.refusal(at: point, in: capture.window(at: point), now: Date(), context: context) {
            return .failure(Refusal(code: drift.code, reason: drift.reason))
        }
        let pid = MacAppActGate.pointPID(x: point.x, y: point.y)
        guard !PersonOnlyWindows.isOwnProcess(pid) else { return .failure(ownWindow) }
        let hit = pid.flatMap { MacPointerSight.element(x: point.x, y: point.y, pid: $0, readingValue: false, context: context) }
        if hit?.secure == true { return .failure(secret) }
        let side = pointSide
        return .success(MacPointMark(frame: MacAXFrame(x: point.x - side / 2, y: point.y - side / 2, w: side, h: side),
            role: hit?.role, label: hit?.title, app: pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }, pid: pid))
    }

    private static func inside(_ inner: MacAXFrame, _ outer: MacAXFrame) -> Bool {
        inner.x >= outer.x - 1 && inner.y >= outer.y - 1
            && inner.x + inner.w <= outer.x + outer.w + 1 && inner.y + inner.h <= outer.y + outer.h + 1
    }
}
