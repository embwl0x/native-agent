import AppKit
import ApplicationServices
import Foundation
import NativeAgentCore
// Blueprint: | `MacFourVerbs+DocumentArrival.swift` | `MacFourVerbs`: whether a go's file or web address arrived in the app that received it: a file when the app's focused or main window's AXDocument is the same file, a web address when the connected browser's active tab, read since the request, or else the window's AXDocument or AXURL equals it after scheme and host case and a trailing literal slash of the encoded path; a redirect or another address stays unresolved, never matched, and so does a file whose identity cannot be read; it is awaited while the app is still launching, its window is new during this go or the connected browser's tab has not answered, and unreadable only for an established window that exposes no address |

extension MacFourVerbs {
    enum DocumentArrival: String {
        case arrived, elsewhere, awaiting, unreadable
    }

    func documentArrival(of address: URL, pid: Int32?, since asked: Date, windowsBefore: Set<Int>,
                         context: MacOperationContext) async -> DocumentArrival {
        guard let pid, !PersonOnlyWindows.isOwnProcess(pid) else { return .unreadable }
        var tabAwaited = false
        if !address.isFileURL, let tab = await browserTab?(pid) {
            if let seen = tab.observedAt, seen >= asked, let url = tab.url {
                return Self.sameWebAddress(url, address) ? .arrived : .elsewhere
            }
            tabAwaited = true
        }
        let shown = Self.windowAddress(pid: pid, web: !address.isFileURL, context: context)
        if let read = shown.address {
            guard address.isFileURL else { return Self.sameWebAddress(read, address) ? .arrived : .elsewhere }
            let file: URL? = read.hasPrefix("/") ? URL(fileURLWithPath: read) : URL(string: read)
            guard let file else { return .unreadable }
            guard file.isFileURL else { return .elsewhere }
            guard let same = Self.sameFile(file, address) else { return .unreadable }
            return same ? .arrived : .elsewhere
        }
        let launching = NSRunningApplication(processIdentifier: pid)?.isFinishedLaunching == false
        let newWindow = SystemMacVisualObstructionProbe.windows().contains {
            $0.ownerPID == pid && $0.layer == 0 && !windowsBefore.contains($0.number)
        }
        return !shown.window || tabAwaited || launching || newWindow ? .awaiting : .unreadable
    }

    private static func windowAddress(pid: Int32, web: Bool, context: MacOperationContext) -> (window: Bool, address: String?) {
        let context = context.with(\.evidence, nil)
        return MacAXExecutionLane.sync {
            let app = AXUIElementCreateApplication(pid)
            guard let window = MacAXAttributeRead.copyElement(app, kAXFocusedWindowAttribute, context: context)
                ?? MacAXAttributeRead.copyElement(app, kAXMainWindowAttribute, context: context) else { return (false, nil) }
            if let document = MacAXAttributeRead.copyString(window, kAXDocumentAttribute, context: context) { return (true, document) }
            guard web, let raw = MacAXAttributeRead.copyRaw(window, kAXURLAttribute, context: context) else { return (true, nil) }
            if CFGetTypeID(raw) == CFURLGetTypeID() { return (true, (raw as! CFURL as URL).absoluteString) }
            return (true, CFGetTypeID(raw) == CFStringGetTypeID() ? raw as! CFString as String : nil)
        }
    }

    static func sameFile(_ lhs: URL, _ rhs: URL) -> Bool? {
        func identity(_ url: URL) -> NSObject? {
            (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
        }
        guard let lhs = identity(lhs), let rhs = identity(rhs) else { return nil }
        return lhs.isEqual(rhs)
    }

    static func sameWebAddress(_ read: String, _ requested: URL) -> Bool {
        func identity(_ url: URL) -> String? {
            guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.host != nil else { return nil }
            parts.scheme = parts.scheme?.lowercased()
            parts.host = parts.host?.lowercased()
            if parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
            return parts.string
        }
        guard let url = URL(string: read), let shown = identity(url), let wanted = identity(requested) else { return false }
        return shown == wanted
    }
}
