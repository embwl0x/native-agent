// Blueprint: | `MacDockItems.swift` | `MacDockItems`: the Dock's items, each known by its title and what it opens, read from the Dock's own list; a picture keeps the ones it showed, and an item it showed or a name is the live item it stands for |
import AppKit
import ApplicationServices
import Foundation
import NativeAgentCore
import NativeAgentShared

enum MacDockItems {
    static let bundleIdentifier = "com.apple.dock"

    struct Item {
        let shown: MacImageCapture.Docked
        let element: AXUIElement
    }

    struct Unfound: Error {
        let code: String
        let reason: String
    }

    static func answers(to app: String) -> Bool {
        MacBackgroundSight.names(app, name: "Dock", bundleIdentifier: bundleIdentifier)
    }

    static func read(context: MacOperationContext) throws(Unfound) -> [Item] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first else {
            throw Unfound(code: "app_not_running", reason: "The Dock is not running.")
        }
        do {
            return try context.holding(\.readDeadline, context.readDeadline ?? Date().addingTimeInterval(MacAXLimits.readSeconds)) { context in
                try MacAXExecutionLane.sync {
                    Result { try MacAXAttributeRead.checked(context: context) { context in
                        try MacAXAttributeRead.checkedElementArray(AXUIElementCreateApplication(dock.pid), kAXChildrenAttribute, context: context)
                            .flatMap { list in
                                try MacAXAttributeRead.checkedElementArray(list, kAXChildrenAttribute, context: context)
                                    .compactMap { try item($0, context: context) }
                            }
                    } }
                }.get()
            }
        } catch {
            throw Unfound(code: "ax_evidence_unavailable", reason: "The Dock could not be read: \(error.localizedDescription)")
        }
    }

    private static func item(_ element: AXUIElement, context: MacOperationContext) throws -> Item? {
        let values: MacAXAttributeRead.Values
        do {
            values = try MacAXAttributeRead.checkedBatch(element, [kAXTitleAttribute, kAXURLAttribute, kAXPositionAttribute, kAXSizeAttribute], context: context)
        } catch let failure as MacAccessibilityReader.NativeReadFailure where failure.status == .invalidUIElement { return nil }
        guard let title = try MacAXAttributeRead.string(values[kAXTitleAttribute], attribute: kAXTitleAttribute),
              let frame = try MacAXAttributeRead.frame(values), frame.w > 0, frame.h > 0 else { return nil }
        let opens = try values[kAXURLAttribute].flatMap { CFGetTypeID($0) == CFURLGetTypeID() ? ($0 as! CFURL) as URL : nil }
        return Item(shown: .init(title: title, url: opens?.absoluteString, x: frame.x, y: frame.y, w: frame.w, h: frame.h), element: element)
    }

    static func now(_ shown: MacImageCapture.Docked, context: MacOperationContext) throws(Unfound) -> Item {
        let same = try read(context: context).filter { $0.shown.title == shown.title && $0.shown.url == shown.url }
        guard let item = same.count == 1 ? same[0] : same.first(where: { $0.shown.frame == shown.frame }) else {
            throw Unfound(code: "dock_item_gone", reason: "\"\(shown.title)\" is no longer in the Dock as it was shown; look again.")
        }
        return item
    }

    static func pictured(context: MacOperationContext) -> [MacImageCapture.Docked]? {
        do {
            return try read(context: context).filter { item in
                item.shown.center.flatMap(hit).map { CFEqual($0, item.element) } == true
            }.map(\.shown)
        } catch {
            nativeLog("A picture was taken without the Dock's items: %@", error.reason)
            return nil
        }
    }

    static func spoken(context: MacOperationContext) -> String {
        do {
            return "mac.act app:\"Dock\" presses its items by name, and right_click opens an item's menu. It holds: "
                + (try read(context: context)).map(\.shown.title).joined(separator: " · ") + "."
        } catch { return error.reason }
    }

    static func holds(_ point: MacPointerPosition) -> Bool {
        MacAXExecutionLane.sync {
            guard let element = hit(point) else { return false }
            var pid: pid_t = 0
            guard unsafe AXUIElementGetPid(element, &pid) == .success,
                  NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundleIdentifier else { return false }
            var role: CFTypeRef?
            return unsafe AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success && role as? String == "AXDockItem"
        }
    }

    private static func hit(_ point: MacPointerPosition) -> AXUIElement? {
        MacAXExecutionLane.sync {
            var element: AXUIElement?
            guard unsafe AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success else { return nil }
            return element
        }
    }

    static func opened(from item: Item, context: MacOperationContext) -> [String] {
        MacAXExecutionLane.sync {
            MacAXAttributeRead.copyElementArray(item.element, kAXChildrenAttribute, context: context)
                .flatMap { MacAXAttributeRead.copyElementArray($0, kAXChildrenAttribute, context: context) }
                .compactMap { MacAXAttributeRead.copyString($0, kAXTitleAttribute, context: context) }
        }
    }
}
