import AppKit
import ApplicationServices
import Foundation
import NativeAgentCore
// Blueprint: | `MacFourVerbs+DocumentArrival.swift` | A file lands in one native window, checked against the same file before, during and after the look. Web addresses match the fresh browser tab or window address. A new window or launching app can still answer. |

extension MacFourVerbs {
    enum DocumentArrival: String {
        case arrived, elsewhere, awaiting, unreadable
    }

    struct FileLanding: Sendable {
        let pid: Int32
        let window: MacAXNativeElementIdentity
        let address: URL
        let file: FileStanding.FileID

        func sameFile(_ read: String?) -> Bool? {
            guard let read, let url = read.hasPrefix("/") ? URL(fileURLWithPath: read) : URL(string: read),
                  url.scheme != nil, url.path.hasPrefix("/") else { return nil }
            guard url.isFileURL else { return false }
            return FileStanding.FileID(url.path).map { $0 == file }
        }

        func matches(_ captured: MacAXWindowIdentity?) -> Bool {
            captured?.pid == pid && captured?.nativeWindow == window && sameFile(captured?.document) == true
        }

        func stands(_ binding: MacSightCaptureBinding, context: MacOperationContext) -> Bool {
            guard binding.root == window, matches(binding.window), FileStanding.FileID(address.path) == file else { return false }
            let current = MacFourVerbs.windowAddress(pid: pid, web: false, context: context)
            return current.window == window && sameFile(current.address) == true
        }
    }

    func documentArrival(of address: URL, pid: Int32?, since asked: Date, windowsBefore: Set<Int>,
                         context: MacOperationContext) async -> (DocumentArrival, FileLanding?) {
        guard let pid, !PersonOnlyWindows.isOwnProcess(pid) else { return (.unreadable, nil) }
        var tabAwaited = false
        if !address.isFileURL, let tab = await browserTab?(pid) {
            if let seen = tab.observedAt, seen >= asked, let url = tab.url {
                return (Self.sameWebAddress(url, address) ? .arrived : .elsewhere, nil)
            }
            tabAwaited = true
        }
        let shown = Self.windowAddress(pid: pid, web: !address.isFileURL, context: context)
        if let window = shown.window, let read = shown.address {
            guard address.isFileURL else { return (Self.sameWebAddress(read, address) ? .arrived : .elsewhere, nil) }
            guard let file = FileStanding.FileID(address.path) else { return (.unreadable, nil) }
            let landing = FileLanding(pid: pid, window: window, address: address, file: file)
            guard let same = landing.sameFile(read) else { return (.unreadable, nil) }
            return same ? (.arrived, landing) : (.elsewhere, nil)
        }
        if shown.window == nil || tabAwaited || NSRunningApplication(processIdentifier: pid)?.isFinishedLaunching == false { return (.awaiting, nil) }
        let newWindow = SystemMacVisualObstructionProbe.windows().contains {
            $0.ownerPID == pid && $0.layer == 0 && !windowsBefore.contains($0.number)
        }
        return (newWindow ? .awaiting : .unreadable, nil)
    }

    private static func windowAddress(pid: Int32, web: Bool, context: MacOperationContext) -> (window: MacAXNativeElementIdentity?, address: String?) {
        let context = context.with(\.evidence, nil)
        return MacAXExecutionLane.sync {
            let app = AXUIElementCreateApplication(pid)
            guard let window = try? MacCommandWindow.owner(of: app, context: context),
                  SystemMacAXElementSource.isWindow(window, context: context) else { return (nil, nil) }
            let native = MacAXNativeElementIdentity(element: window)
            do {
                if !web { return (native, try MacAXWindowIdentity.readDocument(window, context: context)) }
                let keys = [kAXDocumentAttribute, kAXURLAttribute]
                let values = try MacAXAttributeRead.checkedBatch(window, keys, context: context)
                for key in keys {
                    guard let raw = try values[key] else { continue }
                    guard let address = MacWindowPage.address(raw) else { return (native, nil) }
                    if !address.isEmpty { return (native, address) }
                }
                return (native, nil)
            } catch { return (nil, nil) }
        }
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
