import ApplicationServices
import Foundation
import Synchronization
// Blueprint: | `MacLiveWindows.swift` | `MacLiveWindows`: whether a window stands, decided here alone and remembered for one operation or one seat: a dead element does not, nor a sheet or dialog the window that held it no longer lists, nor a window its app listed before and lists no more unless it is on another Space; what cannot be read keeps its last answer, and stands if it never had one; its reads end by the asker's deadline |

final class MacLiveWindows: Sendable {
    private struct Hold: Sendable {
        let window: MacAXNativeElementIdentity
        var holder: MacAXNativeElementIdentity?
        var listed = false
        var stood = true
    }
    private let holds = Mutex<[Hold]>([])

    func standing(_ raw: CFTypeRef?, until: Date?) -> CFTypeRef? {
        guard let raw else { return nil }
        if CFGetTypeID(raw) == AXUIElementGetTypeID() {
            return stands(MacAXNativeElementIdentity(element: raw as! AXUIElement), until: until) ? raw : nil
        }
        guard let members = raw as? [AnyObject], members.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() }) else { return raw }
        let listed = members.map { MacAXNativeElementIdentity(element: $0 as! AXUIElement) }
        let standing = listed.filter { stands($0, listed: listed, until: until) }
        return standing.count == listed.count ? raw : standing.map(\.element) as CFArray
    }

    func stands(_ window: MacAXNativeElementIdentity, listed: [MacAXNativeElementIdentity]? = nil, until: Date? = nil) -> Bool {
        var hold = holds.withLock { $0.first { $0.window == window } } ?? Hold(window: window)
        if let answer = MacAXExecutionLane.sync({ Self.answer(&hold, listed: listed, until: until) }) { hold.stood = answer }
        holds.withLock { holds in
            holds.removeAll { $0.window == window }
            holds.append(hold)
        }
        return hold.stood
    }

    private static func answer(_ hold: inout Hold, listed: [MacAXNativeElementIdentity]?, until: Date?) -> Bool? {
        let window = hold.window
        let role = read(window, kAXRoleAttribute, until: until)
        if role.status == .invalidUIElement { return false }
        let sheet = role.value as? String == kAXSheetRole
        let modal = (read(window, kAXSubroleAttribute, until: until).value as? String).map(MacPerceptionCompiler.modalSubroles.contains) == true
        if sheet || modal || hold.holder != nil {
            let parent = read(window, kAXParentAttribute, until: until)
            if sheet, hold.holder == nil, parent.status == .noValue { return false }
            var holders = [hold.holder].compactMap { $0 }
            if let raw = parent.value, CFGetTypeID(raw) == AXUIElementGetTypeID() {
                let owner = MacAXNativeElementIdentity(element: raw as! AXUIElement)
                if !holders.contains(owner), sheet && holders.isEmpty || read(owner, kAXRoleAttribute, until: until).value as? String != kAXApplicationRole {
                    holders.append(owner)
                }
            }
            let answers = holders.map { lists($0, window, until: until) }
            if let index = answers.firstIndex(of: true) {
                hold.holder = holders[index]
                return true
            }
            if sheet || hold.holder != nil { return answers.isEmpty || answers.contains(nil) ? nil : false }
        }
        guard let listed = listed ?? app(of: window).flatMap({ members(read($0, kAXWindowsAttribute, until: until)) }) else { return nil }
        if listed.contains(window) {
            hold.listed = true
            return true
        }
        return hold.listed ? isOnAnotherSpace(window) : nil
    }

    private static func lists(_ holder: MacAXNativeElementIdentity, _ window: MacAXNativeElementIdentity, until: Date?) -> Bool? {
        let children = read(holder, kAXChildrenAttribute, until: until)
        return children.status == .invalidUIElement ? false : members(children).map { $0.contains(window) }
    }

    private static func isOnAnotherSpace(_ window: MacAXNativeElementIdentity) -> Bool {
        guard let number = MacSeat.number(window),
              let shown = SystemMacVisualObstructionProbe.windows(including: CGWindowID(number)).first(where: { $0.number == number })
        else { return false }
        return !shown.onScreen && MacWindowStanding.onAnotherSpace(number) != false
    }

    private static func app(of window: MacAXNativeElementIdentity) -> MacAXNativeElementIdentity? {
        var pid: pid_t = 0
        guard unsafe AXUIElementGetPid(window.element, &pid) == .success else { return nil }
        return MacAXNativeElementIdentity(element: AXUIElementCreateApplication(pid))
    }

    private static func members(_ read: (status: AXError, value: CFTypeRef?)) -> [MacAXNativeElementIdentity]? {
        if read.status == .noValue { return [] }
        guard let members = read.value as? [AnyObject], members.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() }) else { return nil }
        return members.map { MacAXNativeElementIdentity(element: $0 as! AXUIElement) }
    }

    static func read(_ owner: MacAXNativeElementIdentity, _ attribute: String, until: Date?) -> (status: AXError, value: CFTypeRef?) {
        let patience = min(1, until?.timeIntervalSinceNow ?? 1)
        guard patience > 0 else { return (.cannotComplete, nil) }
        _ = AXUIElementSetMessagingTimeout(owner.element, Float(patience))
        defer { _ = AXUIElementSetMessagingTimeout(owner.element, 0) }
        var value: CFTypeRef?
        let status = unsafe AXUIElementCopyAttributeValue(owner.element, attribute as CFString, &value)
        return (status, status == .success ? value : nil)
    }
}
