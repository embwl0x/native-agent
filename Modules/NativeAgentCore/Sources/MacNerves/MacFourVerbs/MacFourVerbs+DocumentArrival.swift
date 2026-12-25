import AppKit
import ApplicationServices
import Foundation
import NativeAgentCore
// Blueprint: | `MacFourVerbs+DocumentArrival.swift` | `MacFourVerbs`: whether a go's file or web address arrived in the app that received it: a file when the app's focused or main window names the same file by document or filename, a web address when the connected browser's active tab, read since the request, or else the window's AXDocument or AXURL equals it after scheme and host case and a trailing literal slash of the encoded path; a redirect or another address stays unresolved, never matched, and so does a file whose identity cannot be read; it is awaited while the app is still launching, its window is new during this go or the connected browser's tab has not answered, and unreadable only for an established window that exposes no address |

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
            guard let file, file.scheme != nil, file.path.hasPrefix("/") else { return .unreadable }
            guard file.isFileURL else { return .elsewhere }
            guard let same = Self.sameFile(file, address) else { return .unreadable }
            return same ? .arrived : .elsewhere
        }
        if !shown.window || tabAwaited || NSRunningApplication(processIdentifier: pid)?.isFinishedLaunching == false { return .awaiting }
        let newWindow = SystemMacVisualObstructionProbe.windows().contains {
            $0.ownerPID == pid && $0.layer == 0 && !windowsBefore.contains($0.number)
        }
        return newWindow ? .awaiting : .unreadable
    }

    private static func windowAddress(pid: Int32, web: Bool, context: MacOperationContext) -> (window: Bool, address: String?) {
        let context = context.with(\.evidence, nil)
        return MacAXExecutionLane.sync {
            let app = AXUIElementCreateApplication(pid)
            guard let window = try? MacCommandWindow.owner(of: app, context: context),
                  SystemMacAXElementSource.isWindow(window, context: context) else { return (false, nil) }
            do {
                if !web { return (true, try MacAXWindowIdentity.readDocument(window, context: context)) }
                let keys = [kAXDocumentAttribute, kAXURLAttribute]
                let values = try MacAXAttributeRead.checkedBatch(window, keys, context: context)
                for key in keys {
                    guard let raw = try values[key] else { continue }
                    guard let address = MacWindowPage.address(raw) else { return (true, nil) }
                    if !address.isEmpty { return (true, address) }
                }
                return (true, nil)
            } catch { return (false, nil) }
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
