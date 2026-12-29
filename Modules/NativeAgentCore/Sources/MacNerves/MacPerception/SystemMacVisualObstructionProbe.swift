import AppKit
import ApplicationServices
import CoreFoundation
import CoreGraphics
import Darwin
import Foundation
import NativeAgentCore
// Blueprint: | `SystemMacVisualObstructionProbe.swift` | Window stacking, obstruction and hit evidence; a point on the menu bar or on a Dock item is on the system's own chrome, which the Dock, the window server and the window manager (Mission Control) draw |

public struct MacVisualObstruction: Sendable, Equatable {
    public let ownerPID: Int32
    public let ownerName: String
    public let coverage: Double
    public let frame: MacAXFrame

    public func covers(_ other: MacAXFrame) -> Bool {
        min(frame.x + frame.w, other.x + other.w) > max(frame.x, other.x)
            && min(frame.y + frame.h, other.y + other.h) > max(frame.y, other.y)
    }
}

public struct SystemMacVisualObstructionProbe: Sendable {
    public init() {}

    public func obstructions(over frame: MacAXFrame, targetPID: Int32) -> [MacVisualObstruction] {
        let windows = Self.windows()
        let listed = Self.obstructions(in: windows, over: frame, targetPID: targetPID)
        guard listed.isEmpty, let hit = Self.hitPID(x: frame.x + frame.w / 2, y: frame.y + frame.h / 2), hit != targetPID else { return listed }
        let name = NSRunningApplication(processIdentifier: hit)?.localizedName ?? "another app"
        return [MacVisualObstruction(ownerPID: hit, ownerName: name, coverage: 1, frame: frame)]
    }

    static func hitPID(x: Double, y: Double) -> Int32? {
        MacAXExecutionLane.sync {
            var element: AXUIElement?
            guard unsafe AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(x), Float(y), &element) == .success,
                  let element else { return nil }
            var pid: pid_t = 0
            guard unsafe AXUIElementGetPid(element, &pid) == .success, pid > 0 else { return nil }
            return pid
        }
    }

    public static func isSystemChrome(pid: Int32) -> Bool {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = unsafe proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : ""
        return path.hasPrefix("/System/Library/CoreServices/Dock.app/") || path.hasPrefix("/System/Library/CoreServices/WindowManager.app/")
            || (path.hasPrefix("/System/Library/") && path.hasSuffix("/WindowServer"))
    }

    static func onSystemChrome(x: Double, y: Double) -> Bool {
        guard let top = topmost(in: windows(), x: x, y: y), top.layer > 0, isSystemChrome(pid: top.ownerPID) else { return false }
        return top.frame.w * top.frame.h < 0.5 * (NSScreen.screens.first.map { $0.frame.width * $0.frame.height } ?? .infinity)
            || hitPID(x: x, y: y).map(isSystemChrome) == true
    }

    static func topmost(in windows: [MacVisualWindowRecord], x: Double, y: Double) -> MacVisualWindowRecord? {
        windows.first { covers($0) && x >= $0.frame.x && x < $0.frame.x + $0.frame.w && y >= $0.frame.y && y < $0.frame.y + $0.frame.h }
    }

    static func inputTop(in windows: [MacVisualWindowRecord], x: Double, y: Double) -> MacVisualWindowRecord? {
        guard let top = topmost(in: windows, x: x, y: y) else { return nil }
        guard top.layer > 0, let hit = hitPID(x: x, y: y), hit != top.ownerPID else { return top }
        return topmost(in: windows.filter { $0.ownerPID == hit }, x: x, y: y) ?? top
    }

    private static func covers(_ window: MacVisualWindowRecord) -> Bool {
        window.alpha > 0.05 && window.layer >= 0
    }

    static func windows(including window: CGWindowID? = nil, everywhere: Bool = false, own: Bool = false) -> [MacVisualWindowRecord] {
        guard let raw = CGWindowListCopyWindowInfo(
            window != nil ? [.optionIncludingWindow] : everywhere ? [.optionAll] : [.optionOnScreenOnly], window ?? kCGNullWindowID
        ) as? [[String: Any]] else { return [] }
        return raw.compactMap { value -> MacVisualWindowRecord? in
            guard let number = value[kCGWindowNumber as String] as? Int,
                  !(own ? PersonOnlyWindows.isOverlay(number: number) : PersonOnlyWindows.contains(number: number)),
                  let pid = value[kCGWindowOwnerPID as String] as? Int,
                  let layer = value[kCGWindowLayer as String] as? Int,
                  let bounds = value[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return MacVisualWindowRecord(
                number: number,
                ownerPID: Int32(pid),
                ownerName: value[kCGWindowOwnerName as String] as? String ?? "another app",
                layer: layer,
                frame: MacAXFrame(rect),
                alpha: value[kCGWindowAlpha as String] as? Double ?? 1,
                onScreen: value[kCGWindowIsOnscreen as String] as? Bool == true,
                shared: (value[kCGWindowSharingState as String] as? NSNumber)?.uint32Value != CGWindowSharingType.none.rawValue
            )
        }
    }

    static func obstructions(
        in windows: [MacVisualWindowRecord],
        over frame: MacAXFrame,
        targetPID: Int32
    ) -> [MacVisualObstruction] {
        let frameArea = frame.w * frame.h
        guard frameArea > 0,
              let targetIndex = windows.indices.first(where: { index in
                  let window = windows[index]
                  return window.ownerPID == targetPID
                      && intersectionArea(window.frame, frame) / frameArea >= 0.5
              }) else { return [] }
        return windows[..<targetIndex].compactMap { window -> MacVisualObstruction? in
            guard covers(window) else { return nil }
            let coverage = intersectionArea(window.frame, frame) / frameArea
            guard coverage > 0 else { return nil }
            if window.layer > 0 {
                let left = max(window.frame.x, frame.x), right = min(window.frame.x + window.frame.w, frame.x + frame.w)
                let top = max(window.frame.y, frame.y), bottom = min(window.frame.y + window.frame.h, frame.y + frame.h)
                if let hit = hitPID(x: (left + right) / 2, y: (top + bottom) / 2), hit != window.ownerPID { return nil }
            }
            return MacVisualObstruction(ownerPID: window.ownerPID, ownerName: window.ownerName, coverage: coverage, frame: window.frame)
        }
    }

    private static func intersectionArea(_ lhs: MacAXFrame, _ rhs: MacAXFrame) -> Double {
        let width = max(0, min(lhs.x + lhs.w, rhs.x + rhs.w) - max(lhs.x, rhs.x))
        let height = max(0, min(lhs.y + lhs.h, rhs.y + rhs.h) - max(lhs.y, rhs.y))
        return width * height
    }
}
