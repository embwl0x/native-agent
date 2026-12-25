import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import NativeAgentCore
// Blueprint: | `MacPointerSight.swift` | `MacPointerSight`: what the user means by "What is this?": the words selected in the window under their pointer, else what stands under it with a picture of that spot holding that app's own windows alone and the pointer relative to the clipped bounds; NativeAgent's windows, excluded apps and secure input refuse; a secure field's value or selection, and one whose label can't be read, is never read; `selected`, the words selected in a window by its focused field or page, nil where that is not known; `window(of:)`, the title of the window an app has in front, nil where the user excluded that app |

public struct MacPointerSight: Sendable {
    public struct Element: Sendable, Equatable {
        public let role: String
        public let title: String?
        public let value: String?
        public let secure: Bool
        public let frame: MacAXFrame?
        public let window: String?
    }

    public struct Crop: Sendable, Equatable {
        public let data: Data
        public let pointer: CGPoint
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
    public let bundle: String?
    public let window: String?
    public let selection: String?
    public let element: Element?
    public let crop: Crop?
    public let cropGap: String?

    @concurrent public static func read(at pointer: MacPointerPosition?, dataRoot: URL) async -> Result<MacPointerSight, Refusal> {
        guard let pointer else {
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
        if let selected = Self.selection(x: x, y: y, pid: pid, context: context) {
            if let refusal = exclusionRefusal(for: running, dataRoot: dataRoot) { return .failure(refusal) }
            return .success(MacPointerSight(x: x, y: y, app: running?.localizedName, bundle: running?.bundleIdentifier, window: selected.window,
                                            selection: selected.words, element: nil, crop: nil, cropGap: nil))
        }
        let element = Self.element(x: x, y: y, pid: pid, context: context)
        let area = Self.cropArea(x: x, y: y, element: element?.frame)
        let owner = top.flatMap { NSRunningApplication(processIdentifier: $0.ownerPID) }
        let shown = exclusionRefusal(for: owner, dataRoot: dataRoot) == nil ? top?.ownerPID : nil
        let crop: Crop?, gap: String?
        switch await SystemMacScreenCaptureSource().capture(rect: area, of: Set([pid, shown].compactMap { $0 }), context: context) {
        case .success(let shot):
            let bounds = shot.bounds
            if let image = shot.cgImage, let data = try? NativeScreenCapture.png(image) {
                crop = Crop(data: data, pointer: CGPoint(x: (x - bounds.x) / bounds.w, y: (y - bounds.y) / bounds.h))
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
        if let refusal = exclusionRefusal(for: running, dataRoot: dataRoot) ?? (shown == nil ? nil : exclusionRefusal(for: owner, dataRoot: dataRoot)) {
            return .failure(refusal)
        }
        return .success(MacPointerSight(x: x, y: y, app: running?.localizedName, bundle: running?.bundleIdentifier, window: element?.window,
                                        selection: nil, element: element, crop: crop, cropGap: gap))
    }

    @concurrent public static func window(of pid: Int32, dataRoot: URL) async -> String? {
        guard exclusionRefusal(for: NSRunningApplication(processIdentifier: pid), dataRoot: dataRoot) == nil else { return nil }
        let context = MacOperationContext(dataRoot: dataRoot)
        return MacAXExecutionLane.sync {
            MacAXAttributeRead.copyElement(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute, context: context)
                .flatMap { MacAXAttributeRead.copyString($0, kAXTitleAttribute, context: context) }
        }
    }

    private static func selection(x: Double, y: Double, pid: Int32, context: MacOperationContext) -> (words: String, window: String?)? {
        MacAXExecutionLane.sync {
            let application = AXUIElementCreateApplication(pid)
            var under: AXUIElement?
            guard (try? SystemMacAXElementSource.ensureRenderer(application, refresh: true, context: context)) != nil,
                  unsafe AXUIElementCopyElementAtPosition(application, Float(x), Float(y), &under) == .success, let under,
                  let pointed = window(holding: under, role: MacAXAttributeRead.copyString(under, kAXRoleAttribute, context: context), context: context),
                  let words = selected(in: pointed, of: application, context: context) else { return nil }
            return (words, MacAXAttributeRead.copyString(pointed, kAXTitleAttribute, context: context))
        }
    }

    static func selected(in shown: AXUIElement, of application: AXUIElement, context: MacOperationContext) -> String? {
        guard let field = MacAXAttributeRead.copyElement(application, kAXFocusedUIElementAttribute, context: context),
              let role = MacAXAttributeRead.copyString(field, kAXRoleAttribute, context: context),
              let held = window(holding: field, role: role, context: context), CFEqual(held, shown),
              let words = role == "AXWebArea" ? MacWindowPage.selection(in: field, context: context)
                  : keepsNoSecret(MacAXAttributeRead.copyLabel(field, role: role, context: context), role: role)
                  ? MacAXAttributeRead.copyString(field, kAXSelectedTextAttribute, context: context) : nil,
              !words.allSatisfy(\.isWhitespace), MacScreenViewTextRedaction.standaloneSecretReason(words) == nil else { return nil }
        return words
    }

    private static func keepsNoSecret(_ label: MacAXAttributeRead.Label, role: String) -> Bool {
        !label.unreadable
            && !MacScreenViewBuilder.isSecretField(role: role, subrole: label.subrole, label: label.identity)
            && label.identity.map(MacScreenViewTextRedaction.looksLikeSecretLabel) != true
    }

    private static func window(holding element: AXUIElement, role: String?, context: MacOperationContext) -> AXUIElement? {
        role == kAXWindowRole ? element : MacAXAttributeRead.copyElement(element, kAXWindowAttribute, context: context)
    }

    private static func windowTitle(of element: AXUIElement, context: MacOperationContext) -> String? {
        MacAXAttributeRead.copyElement(element, kAXWindowAttribute, context: context)
            .flatMap { MacAXAttributeRead.copyString($0, kAXTitleAttribute, context: context) }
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
            let value: String? = if !readingValue || !keepsNoSecret(label, role: role) { nil } else {
                MacAXAttributeRead.copyRaw(target, kAXValueAttribute, context: context).flatMap { raw -> String? in
                    if CFGetTypeID(raw) == CFStringGetTypeID() { return (raw as! CFString) as String }
                    return SystemMacAXElementSource.stringifiedValue(raw)
                }.map(Self.spoken)
            }
            return Element(role: role, title: title, value: value, secure: secure,
                frame: label.frame ?? MacAXAttributeRead.copyFrame(target, context: context),
                window: readingValue ? windowTitle(of: target, context: context) : nil)
        }
    }

    static func spoken(_ raw: String) -> String {
        if let reason = MacScreenViewTextRedaction.standaloneSecretReason(raw) { return "[redacted: \(reason)]" }
        let line = raw.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.count > wordLimit ? String(line.prefix(wordLimit)) + "…" : line
    }

    static func cropArea(x: Double, y: Double, element: MacAXFrame?) -> MacAXFrame {
        padded(element) ?? MacAXFrame(x: x - cropWidth / 2, y: y - cropHeight / 2, w: cropWidth, h: cropHeight)
    }

    public var subject: CGRect {
        if let frame = Self.padded(element?.frame) {
            let area = CGRect(x: frame.x, y: frame.y, width: frame.w, height: frame.h)
            if area.contains(CGPoint(x: x, y: y)) { return area }
        }
        return CGRect(x: x, y: y, width: 0, height: 0).insetBy(dx: -Self.padding, dy: -Self.padding)
    }

    private static func padded(_ element: MacAXFrame?) -> MacAXFrame? {
        if let frame = element, [frame.x, frame.y, frame.w, frame.h].allSatisfy(\.isFinite), frame.w > 0, frame.h > 0,
           frame.w + 2 * padding <= cropWidth, frame.h + 2 * padding <= cropHeight {
            return MacAXFrame(x: frame.x - padding, y: frame.y - padding, w: frame.w + 2 * padding, h: frame.h + 2 * padding)
        }
        return nil
    }
}
