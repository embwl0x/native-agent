import AppKit
import ApplicationServices
import CoreFoundation
import CoreGraphics
import Darwin
import Foundation
import NativeAgentCore
// Blueprint: | `MacWindowStanding.swift` | `MacWindowStanding`: where a window stands when it is looked at, read and never changed: in view, covered, minimized, hidden with its app, on another Space or off the screen for a reason macOS does not give, and whether its app keeps it out of pictures; its words say what an act would have to do to see it; `unread`, why an app that has windows offers none to read |

struct MacWindowStanding: Sendable, Equatable {
    enum Place: String, Sendable {
        case inView = "in_view", unconfirmed, covered, minimized, hidden, otherSpace = "other_space", offScreen = "off_screen"

        func words(app: String, page: Bool) -> String? {
            let forward = "mac.go name:\"\(app)\" front:true"
            let still = "it is not being drawn, so this is what \(app) still says of it, and a picture is the last one drawn."
            return switch self {
            case .inView: nil
            case .unconfirmed: "I couldn’t tell whether this window is in view."
            case .covered: "None of this window is in view: other windows or the screen's edge cover it. It was read where it stands."
                + (page ? " \(app) may stop drawing a page nobody can see, so the page can be as it was last drawn; an act on it brings it into view first." : "")
            case .minimized: "This window is minimized: \(still) \(forward) brings it back."
            case .hidden: "\(app) is hidden: \(still) \(forward) shows it."
            case .otherSpace: "This window is on another Space: \(still) \(forward) goes there."
            case .offScreen: "This window is not on the screen, and macOS does not say why: \(still) \(forward) brings \(app) forward."
            }
        }
    }

    let place: Place
    let shielded: Bool

    static func read(_ window: MacAXNativeElementIdentity, pid: Int32, context: MacOperationContext) -> Self? {
        guard let number = MacSeat.number(window),
              let record = SystemMacVisualObstructionProbe.windows(including: CGWindowID(number)).first(where: { $0.number == number })
        else { return nil }
        let place: Place = if NSRunningApplication(processIdentifier: pid)?.isHidden == true { .hidden }
            else if record.onScreen { MacSeat.inView(number).map { $0 ? Place.inView : .covered } ?? .unconfirmed }
            else if minimized(window, context: context) { .minimized }
            else { onAnotherSpace(number) == true ? .otherSpace : .offScreen }
        return Self(place: place, shielded: !record.shared)
    }

    static func unread(pid: Int32) -> (place: Place, titles: [String])? {
        if NSRunningApplication(processIdentifier: pid)?.isHidden == true { return (.hidden, []) }
        let away = (MacOwnWindows.present() ?? [:]).filter { $0.value.pid == pid && onAnotherSpace($0.key) == true }
        return away.isEmpty ? nil : (.otherSpace, away.sorted { $0.key < $1.key }.map { $0.value.title }.filter { !$0.isEmpty })
    }

    static func unpictured(_ window: MacAXWindowIdentity, context: MacOperationContext) -> String? {
        guard let native = window.nativeWindow, let standing = read(native, pid: window.pid, context: context) else { return nil }
        let app = NSRunningApplication(processIdentifier: window.pid)?.localizedName ?? "the app"
        if standing.shielded { return "\(app) keeps this window out of pictures; its text can still be read." }
        return standing.place == .covered ? nil : standing.place.words(app: app, page: false)
    }

    private static func minimized(_ window: MacAXNativeElementIdentity, context: MacOperationContext) -> Bool {
        MacAXExecutionLane.sync {
            (try? MacAXAttributeRead.checkedBool(window.element, kAXMinimizedAttribute, context: context.with(\.evidence, nil))) == true
        }
    }

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias CopyDisplays = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private static let mainConnection = unsafe dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SLSMainConnectionID")
        .map { unsafe unsafeBitCast($0, to: MainConnection.self) }
    private static let copySpaces = unsafe dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SLSCopySpacesForWindows")
        .map { unsafe unsafeBitCast($0, to: CopySpaces.self) }
    private static let copyDisplays = unsafe dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SLSCopyManagedDisplaySpaces")
        .map { unsafe unsafeBitCast($0, to: CopyDisplays.self) }
    private static let everySpace: Int32 = 7

    static func onAnotherSpace(_ number: Int) -> Bool? {
        guard let mainConnection, let copySpaces = unsafe copySpaces, let copyDisplays = unsafe copyDisplays,
              let holding = unsafe copySpaces(mainConnection(), everySpace, [NSNumber(value: number)] as CFArray)?.takeRetainedValue() as? [Int],
              let displays = unsafe copyDisplays(mainConnection())?.takeRetainedValue() as? [[String: Any]]
        else { return nil }
        let showing = displays.compactMap { ($0["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int }
        return showing.isEmpty || showing.count < displays.count ? nil : !holding.isEmpty && !holding.contains(where: showing.contains)
    }
}
