import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacKnownControl.swift` | `MacKnownControl`: one control of an app, in the window it was seen in and with the app version it was last seen in, and what pressing it did: whether it opened a place, what appeared, what closed, what else it changed, by which route and when; only named controls with a lasting handle are kept, never rows, page content, document tabs, typed text or anything redacted |

public struct MacKnownControl: Codable, Sendable, Equatable {
    public struct Place: Codable, Sendable, Hashable {
        public let window: String
        public let handle: String
        public let name: String
        public let kind: String
    }

    public enum Deed: String, Codable, Sendable, CaseIterable {
        case edited, saved, made, switched, answered, closed, set, turned, started, copied, left, quit

        var words: String {
            switch self {
            case .edited: "changes what is in the window"
            case .saved: "saves"
            case .made: "makes a document"
            case .switched: "puts another document in the window"
            case .answered: "answers a dialog"
            case .closed: "closes a window"
            case .set: "changes a setting"
            case .turned: "is no longer the same control once pressed"
            case .started: "starts something running"
            case .copied: "changes the clipboard"
            case .left: "goes to another app"
            case .quit: "quits the app"
            }
        }
    }

    struct Standing: Codable, Sendable, Equatable {
        let filed: Bool
        let edited: Bool?
    }

    struct Effect: Codable, Sendable, Equatable {
        var opened = false
        var appeared: Set<String> = []
        var closed: Set<String> = []
        var deeds: Set<Deed> = []
        var isEmpty: Bool { !opened && appeared.isEmpty && closed.isEmpty && deeds.isEmpty }
    }

    public let app: String
    var version: String?
    public let place: Place
    public var appeared: [Place]
    public var opened: Bool
    public var deeds: [Deed]
    var effect: Effect
    var asked: Standing?
    var certain: Bool
    public var byPointer: Bool
    public var landed: Bool
    public var presses: Int
    public var at: String

    static let menuBar = "AXMenuBar"
    var menuPath: String? { place.window == Self.menuBar ? place.name : nil }

    func isKnown(in version: String?) -> Bool { version != nil && version == self.version }

    func onlyOpens(as standing: Standing?) -> Bool {
        opened && deeds.isEmpty && certain && (asked == nil || asked == standing)
    }

    func nature(as standing: Standing?, in version: String?) -> String {
        let seen = isKnown(in: version) ? "" : " (not yet known from this version of the app)"
        if !deeds.isEmpty { return "which " + deeds.map(\.words).joined(separator: " and ") + seen }
        if !opened { return "which showed it once without being seen to open a window, sheet, popover, menu or tab, so it may do more than show it" + seen }
        if asked != nil, asked != standing { return "which asked first the last time, and may act without asking now" + seen }
        return "which I have only pressed where a change to the window could not be told, so it may change it" + seen
    }

    static let kinds: Set<String> = ["button", "menu", "popup", "checkbox", "switch", "radio", "tab", "menu item", "disclosure", "stepper", "slider",
                                     "text", "text area", "combo", "search field"]
    private static let windowButtons: Set<String> = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"]
    private static let tabRoles: Set<String> = ["AXTab", "AXRadioButton"]
    static let longestName = 60

    static func windowKind(role: String?, subrole: String?) -> String {
        (role ?? "AXWindow") + (subrole.map { "/" + $0 } ?? "")
    }

    static func controls(in percept: MacLookPercept, window: String, document: String?) -> [Place] {
        let tabs = documentTabs(in: percept)
        var seen: Set<String> = []
        return percept.affordances.compactMap { control in
            guard !control.handle.isEmpty, !control.handleAmbiguous, !control.secret, !control.inContent, control.role != "AXStaticText", control.labelSource == "title",
                  !MacLookFrame.withheld(control.labelJSON), !windowButtons.contains(control.subrole ?? ""), !tabs.contains(control.path),
                  let name = control.displayLabel, isControlName(name, title: percept.windowTitle, document: document) else { return nil }
            let kind = MacScreenRender.kindName(role: control.role)
            guard kinds.contains(kind), seen.insert(control.handle).inserted else { return nil }
            return Place(window: window, handle: control.handle, name: name, kind: kind)
        }
    }

    static func isControlName(_ name: String, title: String?, document: String?) -> Bool {
        let plain = MacFourVerbs.normalize(name)
        guard !plain.isEmpty, name.count <= longestName else { return false }
        let ending = (name as NSString).pathExtension
        guard ending.isEmpty || ending.count > 5 || ending.contains(where: { !$0.isLetter && !$0.isNumber }) else { return false }
        if let title, MacFourVerbs.normalize(title) == plain { return false }
        guard let document else { return true }
        let stem = MacFourVerbs.normalize((document as NSString).lastPathComponent.replacingOccurrences(of: "." + (document as NSString).pathExtension, with: ""))
        return stem.isEmpty || !plain.contains(stem)
    }

    private static func documentTabs(in percept: MacLookPercept) -> Set<[Int]> {
        let title = MacFourVerbs.normalize(percept.windowTitle ?? "")
        let groups = Dictionary(grouping: percept.affordances.filter { tabRoles.contains($0.role) }) { Array($0.path.dropLast()) }
        return Set(groups.values.filter { tabs in
            tabs.contains { tab in
                let label = MacFourVerbs.normalize(tab.label)
                if !label.isEmpty, !title.isEmpty, title.contains(label) || label.contains(title) { return true }
                return percept.affordances.contains { $0.path.count > tab.path.count && $0.path.starts(with: tab.path) }
            }
        }.flatMap { $0.map(\.path) })
    }
}
