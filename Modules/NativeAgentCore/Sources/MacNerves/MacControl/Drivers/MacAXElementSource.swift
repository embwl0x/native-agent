import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import ApplicationServices
import AppKit
import DeskCore
import CoreGraphics
import UserNotifications
import SenseCore
import os
import CoreText
import ScreenCaptureKit
// Blueprint: | `MacAXElementSource.swift` | Read-only AX contracts preserve gaps and observation-bound focus; `actingApp` is the app the act's seat is on, else the one the keys go to |
public protocol MacAXElementSource: Sendable {
    func isTrusted() -> Bool
    func frontmostApp() -> MacAXAppInfo?
    func frontmostWindowRoot(context: MacOperationContext) -> MacAXElementRef?
    func documentScrollTargetIsCurrent(window: MacAXElementRef, container: MacAXElementRef, frame: MacAXFrame, pid: Int32, context: MacOperationContext) -> Bool
    func windowRoot(pid: Int32, context: MacOperationContext) -> MacAXElementRef?
    func windowRoot(pid: Int32, titled title: String, context: MacOperationContext) -> MacAXElementRef?
    func windowRoots(pid: Int32, context: MacOperationContext) -> [MacAXWindowHandle]
    func appInfo(pid: Int32) -> MacAXAppInfo?
    func runningApps() -> [MacAXAppInfo]
    func menuBarRoot(pid: Int32, context: MacOperationContext) -> MacAXElementRef?
    func transientMenuRoots(pid: Int32, context: MacOperationContext) -> [MacAXElementRef]
    func attributes(of ref: MacAXElementRef, context: MacOperationContext) -> MacAXAttributes?
    func checkedAttributes(of ref: MacAXElementRef, context: MacOperationContext) throws -> MacAXAttributes
    func liesWhollyOutside(_ ref: MacAXElementRef, bounds: MacAXFrame, context: MacOperationContext) -> Bool
    func checkedMaskingAttributes(of ref: MacAXElementRef, context: MacOperationContext) throws -> MacAXAttributes
    func settableAttributes(of ref: MacAXElementRef, context: MacOperationContext) -> [String]
    func children(of ref: MacAXElementRef, context: MacOperationContext) -> [MacAXElementRef]
    func checkedChildList(of ref: MacAXElementRef, role: String?, context: MacOperationContext) throws -> (attribute: String, count: Int)
    func children(of ref: MacAXElementRef, limit: Int, context: MacOperationContext) -> [MacAXElementRef]
    func checkedChildren(of ref: MacAXElementRef, list: (attribute: String, count: Int), limit: Int, context: MacOperationContext) throws -> [MacAXElementRef]
    func checkedChildren(of ref: MacAXElementRef, role: String?, limit: Int, context: MacOperationContext) throws -> (children: [MacAXElementRef], total: Int)
    func focusedElementPath(context: MacOperationContext) -> [Int]?
    func focusedElementPath(relativeTo root: MacAXElementRef?, context: MacOperationContext) -> [Int]?
    func focusedElementPath(in snapshot: MacAXTreeSnapshot, relativeTo root: MacAXElementRef, context: MacOperationContext) -> [Int]?
    func elementHash(_ ref: MacAXElementRef) -> Int?
    func sameElement(_ lhs: MacAXElementRef, _ rhs: MacAXElementRef) -> Bool
}

extension MacAXElementSource {
    func actingApp(context: MacOperationContext) -> MacAXAppInfo? {
        guard let seat = context.seat else { return frontmostApp() }
        return appInfo(pid: seat.pid)
    }
}
