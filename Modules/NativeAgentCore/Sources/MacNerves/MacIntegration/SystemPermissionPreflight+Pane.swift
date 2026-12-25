import AppKit
import Foundation
// Blueprint: | `SystemPermissionPreflight+Pane.swift` | What System Settings has on screen, read only: its window, and with Accessibility the pane's title and its one list of apps with their switches; a list not wholly read is no list |

public struct SettingsPane: Equatable, Sendable {
    public let title: String
    public var apps: [String: Bool]?
}

extension SystemPermissionPreflight {
    public static let settingsBundleID = "com.apple.systempreferences"

    public static var settingsApp: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: settingsBundleID).first { !$0.isTerminated }
    }

    public static func settingsWindow(_ known: CGWindowID?) -> (number: CGWindowID, frame: CGRect)? {
        guard let pid = settingsApp?.pid else { return nil }
        let windows = CGWindowListCopyWindowInfo(known == nil ? [.optionOnScreenOnly, .excludeDesktopElements] : .optionIncludingWindow,
                                                 known ?? kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.compactMap { window -> (number: CGWindowID, frame: CGRect)? in
            guard window[kCGWindowOwnerPID as String] as? Int32 == pid, window[kCGWindowLayer as String] as? Int == 0,
                  window[kCGWindowIsOnscreen as String] as? Bool == true, let number = window[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.width >= 300, frame.height >= 300 else { return nil }
            return (number, frame)
        }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    @concurrent public static func settingsPane() async -> SettingsPane? {
        let context = MacOperationContext(observationMode: .passive)
        return MacAXExecutionLane.sync {
            context.holding(\.readDeadline, Date().addingTimeInterval(MacAXLimits.readSeconds)) { context in
                let source = SystemMacAXElementSource()
                guard source.isTrusted(), let pid = settingsApp?.pid,
                      let window = source.windowRoots(pid: pid, context: context).first(where: {
                          $0.identity.role == "AXWindow" && $0.identity.title?.isEmpty == false
                      }), let title = window.identity.title else { return nil }
                return SettingsPane(title: title, apps: try? apps(in: window.ref, source: source, context: context))
            }
        }
    }

    private struct NotOneWholeList: Error {}

    private static func apps(in window: MacAXElementRef, source: SystemMacAXElementSource, context: MacOperationContext) throws -> [String: Bool] {
        func whole(_ root: MacAXElementRef) throws -> [MacAXNode] {
            let read = MacAccessibilityReader.walk(source: source, root: root, limits: .deepPage, context: context)
            guard !read.truncated else { throw NotOneWholeList() }
            return read.nodes
        }
        func isSwitch(_ node: MacAXNode) -> Bool { ["AXCheckBox", "AXSwitch"].contains(node.attributes.role) }
        let nodes = try whole(window)
        let lists = nodes.filter { list in
            MacAXAttributeRead.listRoles.contains(list.attributes.role) && nodes.contains { isSwitch($0) && $0.path.starts(with: list.path) }
        }
        guard lists.count == 1, let list = lists.first, let ref = list.element, let element = source.element(ref) else { throw NotOneWholeList() }
        let attribute = list.attributes.role == "AXList" ? kAXChildrenAttribute : kAXRowsAttribute
        guard let count = try MacAXAttributeRead.arrayCount(element, attribute, context: context) else { throw NotOneWholeList() }
        let rows = try source.checkedChildren(of: ref, list: (attribute, count), limit: count, context: context)
        guard count > 0, rows.count == count else { throw NotOneWholeList() }
        return try Dictionary(rows.map { row -> (String, Bool) in
            let cells = try whole(row)
            let switches = cells.filter(isSwitch)
            let names: [String?] = cells.filter { $0.attributes.role == "AXStaticText" }.flatMap { [$0.attributes.value, $0.attributes.title] }
                + switches.map(\.attributes.title)
            guard switches.count == 1, let state = switches.first?.attributes.state,
                  let name = names.compactMap({ $0 }).first(where: { !$0.isEmpty }) else { throw NotOneWholeList() }
            return (name, state == "checked")
        }, uniquingKeysWith: { $0 || $1 })
    }
}
