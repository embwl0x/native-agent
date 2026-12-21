import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import NativeAgentCore
// Blueprint: | `MacPointerSight.swift` | `MacPointerSight`: what is under the user's pointer for "What is this?"; NativeAgent's windows, excluded apps and secure input refuse; a secure field's value is never read |

public struct MacPointerSight: Sendable {
    public struct Element: Sendable, Equatable {
        public let role: String
        public let title: String?
        public let value: String?
        public let secure: Bool
        public let frame: MacAXFrame?
    }

    public struct Crop: Sendable, Equatable {
        public let data: Data
        public let mime: String
        public let name: String
    }

    public struct Refusal: Error, Sendable, Equatable {
        public let code: String
        public let notice: String
    }

    public static let padding = 24.0
    public static let cropWidth = 640.0
    public static let cropHeight = 480.0
    static let wordLimit = 120

    public let x: Double
    public let y: Double
    public let app: String?
    public let element: Element?
    public let crop: Crop?
    public let cropGap: String?

    @concurrent public static func read(dataRoot: URL) async -> Result<MacPointerSight, Refusal> {
        guard let pointer = SystemMacPointerPositionSource().currentPosition() else {
            return .failure(Refusal(code: "pointer_unknown", notice: "I couldn't tell where the pointer is, so I didn't look."))
        }
        let x = pointer.x, y = pointer.y
        let top = SystemMacVisualObstructionProbe.topmost(in: SystemMacVisualObstructionProbe.windows(), x: x, y: y)
        let hit = SystemMacVisualObstructionProbe.hitPID(x: x, y: y)
        if PersonOnlyWindows.contains(point: CGPoint(x: x, y: y)) || PersonOnlyWindows.isOwnProcess(top?.ownerPID) {
            return .failure(Refusal(code: "own_window", notice: "That's NativeAgent's own window; point at another app and ask again."))
        }
        guard let pid = PersonOnlyWindows.isOwnProcess(hit) ? top?.ownerPID : hit ?? top?.ownerPID else {
            return .failure(Refusal(code: "app_unknown", notice: "I couldn't tell which app is under the pointer, so I didn't look."))
        }
        let running = NSRunningApplication(processIdentifier: pid)
        if let refusal = exclusionRefusal(for: running, dataRoot: dataRoot) {
            return .failure(refusal)
        }
        guard !MacSecureEventInput.isEnabled() else {
            return .failure(Refusal(code: MacActClosedLoop.secureInputReason,
                notice: "Secure input is on (a password field has the keyboard), so I didn't look."))
        }
        let context = MacOperationContext(dataRoot: dataRoot)
        let element = Self.element(x: x, y: y, pid: pid, context: context)
        let area = Self.cropArea(x: x, y: y, element: element?.frame)
        let crop: Crop?, gap: String?
        switch await SystemMacScreenCaptureSource().capture(rect: area, context: context) {
        case .success(let shot):
            if let image = shot.cgImage, let encoded = try? NativeScreenCapture.encodeForChat(image) {
                crop = Crop(data: encoded.data, mime: encoded.mime, name: encoded.name)
                gap = nil
            } else {
                crop = nil
                gap = "The picture of that spot could not be made."
            }
        case .failure(.screenRecordingNotTrusted):
            crop = nil
            gap = "NativeAgent doesn't have Screen Recording permission, so there's no picture."
        case .failure(let failure):
            crop = nil
            gap = "The picture of that spot failed: \(failure.localizedDescription)"
        }
        if let refusal = exclusionRefusal(for: running, dataRoot: dataRoot) {
            return .failure(refusal)
        }
        return .success(MacPointerSight(x: x, y: y, app: running?.localizedName, element: element, crop: crop, cropGap: gap))
    }

    private static func exclusionRefusal(for running: NSRunningApplication?, dataRoot: URL) -> Refusal? {
        guard let bundle = running?.bundleIdentifier else { return nil }
        let policy: ActivityPolicy
        do { policy = try ActivityPolicyStore(dataRoot: dataRoot).loadChecked() } catch {
            return Refusal(code: "policy_unavailable", notice: "Your excluded-apps list couldn't be read.")
        }
        if ActivityPolicy.defaultExcludedBundleIDs.contains(bundle) || policy.isExcluded(bundleID: bundle) {
            return Refusal(code: "excluded_app", notice: "\(running?.localizedName ?? "That app") is excluded.")
        }
        return nil
    }

    static func element(x: Double, y: Double, pid: Int32, readingValue: Bool = true, context: MacOperationContext) -> Element? {
        MacAXExecutionLane.sync {
            guard pid > 0, !PersonOnlyWindows.isOwnProcess(pid), x.isFinite, y.isFinite else { return nil }
            let application = AXUIElementCreateApplication(pid)
            guard (try? SystemMacAXElementSource.ensureRenderer(application, refresh: true, context: context)) != nil else { return nil }
            var target: AXUIElement?
            guard unsafe AXUIElementCopyElementAtPosition(application, Float(x), Float(y), &target) == .success, let target,
                  let role = MacAXAttributeRead.copyString(target, kAXRoleAttribute, context: context) else { return nil }
            let label = MacAXAttributeRead.copyLabel(target, role: role, context: context)
            let secure = MacActClosedLoop.isSecureField(role: role, subrole: label.subrole)
            let title = label.identity.map(Self.spoken)
            let value: String? = if !readingValue || secure || title.map(MacScreenViewTextRedaction.looksLikeSecretLabel) == true { nil } else {
                MacAXAttributeRead.copyRaw(target, kAXValueAttribute, context: context).flatMap { raw -> String? in
                    if CFGetTypeID(raw) == CFStringGetTypeID() { return (raw as! CFString) as String }
                    return SystemMacAXElementSource.stringifiedValue(raw)
                }.map(Self.spoken)
            }
            return Element(role: role, title: title, value: value, secure: secure,
                frame: label.frame ?? MacAXAttributeRead.copyFrame(target, context: context))
        }
    }

    static func spoken(_ raw: String) -> String {
        if let reason = MacScreenViewTextRedaction.standaloneSecretReason(raw) { return "[redacted: \(reason)]" }
        let line = raw.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.count > wordLimit ? String(line.prefix(wordLimit)) + "…" : line
    }

    static func cropArea(x: Double, y: Double, element: MacAXFrame?) -> MacAXFrame {
        if let frame = element, [frame.x, frame.y, frame.w, frame.h].allSatisfy(\.isFinite), frame.w > 0, frame.h > 0,
           frame.w + 2 * padding <= cropWidth, frame.h + 2 * padding <= cropHeight {
            return MacAXFrame(x: frame.x - padding, y: frame.y - padding, w: frame.w + 2 * padding, h: frame.h + 2 * padding)
        }
        return MacAXFrame(x: x - cropWidth / 2, y: y - cropHeight / 2, w: cropWidth, h: cropHeight)
    }
}
