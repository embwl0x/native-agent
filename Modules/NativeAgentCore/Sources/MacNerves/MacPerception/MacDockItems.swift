// Blueprint: | `MacDockItems.swift` | `MacDockItems`: the Dock's items as the screen holds them now, each its title and frame, read from the Dock's own list; a picture keeps them so a point on an icon follows that icon when the Dock shifts |
import AppKit
import ApplicationServices
import NativeAgentCore

enum MacDockItems {
    static func read(context: MacOperationContext) -> [MacImageCapture.Docked] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return [] }
        return MacAXExecutionLane.sync {
            let app = AXUIElementCreateApplication(dock.processIdentifier)
            return MacAXAttributeRead.copyElementArray(app, kAXChildrenAttribute, context: context).flatMap { list in
                MacAXAttributeRead.copyElementArray(list, kAXChildrenAttribute, context: context).compactMap { item in
                    guard let title = MacAXAttributeRead.copyString(item, kAXTitleAttribute, context: context), !title.isEmpty,
                          let frame = try? MacAXAttributeRead.checkedFrame(item, context: context), frame.w > 0, frame.h > 0 else { return nil }
                    return MacImageCapture.Docked(title: title, x: frame.x, y: frame.y, w: frame.w, h: frame.h)
                }
            }
        }
    }

    static func follow(_ shown: MacImageCapture.Docked, context: MacOperationContext) -> MacImageCapture.Docked? {
        read(context: context).filter { $0.title == shown.title }
            .min { abs($0.x - shown.x) + abs($0.y - shown.y) < abs($1.x - shown.x) + abs($1.y - shown.y) }
    }
}
