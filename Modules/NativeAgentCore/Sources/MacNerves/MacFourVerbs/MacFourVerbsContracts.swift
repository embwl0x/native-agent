import Foundation
import CoreGraphics
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacFourVerbsContracts.swift` | `MacFourVerbsSupplementalTarget`, `MacFourVerbsSupplement`, `MacFourVerbsSupplementalPerceptionSource`; four verbs dispatch through `MacControlClient`; permissionRemedy is the shared macOS grant remedy builder consumed by SystemPermissionPreflight and lower-level MacControl producers |

public struct MacFourVerbsSupplementalTarget: Sendable, Equatable {
    public let role: String?
    public let actions: [String]
    public let settableAttributes: [String]
    public let sourceAXPath: [Int]?
    public let enabled: Bool?
    public let label: MacScreenText?
    public let aliases: [String]
    public let kind: String
    public let secret: Bool
    public let frame: MacAXFrame
    public let observedFrame: MacAXFrame
    public let excludedFrames: [MacAXFrame]
    public let provenance: MacScreenRender.Provenance
    public let viewId: String?
    public let mark: Int?
    public let ordinal: Int?
    public let regionOnly: Bool
    public let physicalOnly: Bool
    public let motionUncertain: Bool

    public init(
        label: MacScreenText?,
        aliases: [String] = [],
        kind: String,
        secret: Bool = false,
        frame: MacAXFrame,
        observedFrame: MacAXFrame? = nil,
        excludedFrames: [MacAXFrame] = [],
        provenance: MacScreenRender.Provenance,
        viewId: String? = nil,
        mark: Int? = nil,
        ordinal: Int? = nil,
        regionOnly: Bool = false,
        physicalOnly: Bool = false,
        motionUncertain: Bool = false,
        sourceAXPath: [Int]? = nil,
        enabled: Bool? = true,
        role: String? = nil,
        actions: [String] = [],
        settableAttributes: [String] = []
    ) {
        self.role = role
        self.actions = actions
        self.settableAttributes = settableAttributes
        self.label = label
        self.aliases = aliases
        self.kind = kind
        self.secret = secret
        self.frame = frame
        self.observedFrame = observedFrame ?? frame
        self.excludedFrames = excludedFrames
        self.provenance = provenance
        self.viewId = viewId
        self.mark = mark
        self.ordinal = ordinal
        self.regionOnly = regionOnly
        self.physicalOnly = physicalOnly
        self.motionUncertain = motionUncertain
        self.sourceAXPath = sourceAXPath
        self.enabled = enabled
    }
}

public struct MacFourVerbsSupplement: Sendable, Equatable {
    public let appName: String?
    public let bundleIdentifier: String?
    public let visibleFrame: MacAXFrame?
    public let pointer: MacPointerPosition?
    public let pointerFrame: MacAXFrame?
    public let contents: [MacScreenRender.Content]
    public let controls: [MacScreenRender.Control]
    public let values: [MacScreenRender.Value]
    public let targets: [MacFourVerbsSupplementalTarget]
    public let obstructions: [MacAXFrame]
    public let diagnostics: [String: JSONValue]

    public init(
        appName: String? = nil,
        bundleIdentifier: String? = nil,
        visibleFrame: MacAXFrame? = nil,
        pointer: MacPointerPosition? = nil,
        pointerFrame: MacAXFrame? = nil,
        contents: [MacScreenRender.Content] = [],
        controls: [MacScreenRender.Control] = [],
        values: [MacScreenRender.Value] = [],
        targets: [MacFourVerbsSupplementalTarget] = [],
        obstructions: [MacAXFrame] = [],
        diagnostics: [String: JSONValue] = [:]
    ) {
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.visibleFrame = visibleFrame
        self.pointer = pointer
        self.pointerFrame = pointerFrame
        self.contents = contents
        self.controls = controls
        self.values = values
        self.targets = targets
        self.obstructions = obstructions
        self.diagnostics = diagnostics
    }
}

public protocol MacFourVerbsSupplementalPerceptionSource: Sendable {
    func observe(app: String?, turn: Turn, context: MacOperationContext) async -> MacFourVerbsSupplement?
    func rejected()
    func clearActPicture()
    func actObserved(frameID: String?, before: CGImage?, imageTargeted: Bool, point: MacPointerPosition?, step: Int?, failure: [String: JSONValue]?)
}

extension MacFourVerbsSupplementalPerceptionSource {
    public func clearActPicture() {}
    public func actObserved(frameID: String?, before: CGImage?, imageTargeted: Bool, point: MacPointerPosition?, step: Int?, failure: [String: JSONValue]?) {}
}

public struct SystemMacFourVerbsClock: Sendable {
    public init() {}
    public func monotonicSeconds() -> Double { ProcessInfo.processInfo.systemUptime }
    public func sleep(seconds: Double) async {
        guard seconds > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

public enum MacTypeMode: String, Sendable {
    case replace, append
}

public struct MacImagePlace: Sendable, Equatable {
    public let image: String?
    public let at: MacPointerPosition
    public let to: MacPointerPosition?

    public init(image: String?, at: MacPointerPosition, to: MacPointerPosition? = nil) {
        self.image = image
        self.at = at
        self.to = to
    }
}

public struct MacActStep: Sendable, Equatable {
    public let verb: String
    public let target: String
    public let text: String?
    public let mode: MacTypeMode
    public let to: String?
    public let place: MacImagePlace?
    public let holding: String?
    public let button: String?
    public let handle: String?
    public let frameID: String?
    public let direction: String?
    public let scrollAmount: Int?
    public let until: String?
    public let within: Double?
    public var waitsOnly: Bool { verb == "wait" }

    public init(verb: String, target: String, text: String? = nil, mode: MacTypeMode = .replace,
                to: String? = nil, place: MacImagePlace? = nil, holding: String? = nil, button: String? = nil,
                handle: String? = nil, frameID: String? = nil, direction: String? = nil, scrollAmount: Int? = nil,
                until: String? = nil, within: Double? = nil) {
        self.verb = verb
        self.target = target
        self.text = text
        self.mode = mode
        self.to = to
        self.place = place
        self.holding = holding
        self.button = button
        self.handle = handle
        self.frameID = frameID
        self.direction = direction
        self.scrollAmount = scrollAmount
        self.until = until
        self.within = within
    }
}


public struct MacFourVerbsReply: Sendable, Equatable {
    public let ok: Bool
    public let text: String
    public let detail: [String: JSONValue]

    static let bodyOnlyDetail: Set<String> = [
        "vision_value_text", "observed_after", "verified", "verification_evidence", "verification_scope", "status_note", "posted_events",
        "operationId", "operationState",
    ]

    public var agentDetail: [String: JSONValue] {
        var visible = detail.filter { !Self.bodyOnlyDetail.contains($0.key) }
        if visible["verification"] == .string("satisfied") { visible["verification"] = .string("verified") }
        return visible
    }

    public init(ok: Bool, text: String, detail: [String: JSONValue] = [:]) {
        self.ok = ok
        self.text = text
        var detail = detail
        if !ok, detail["remedy"] == nil, case .string(let code)? = detail["error"] {
            detail["remedy"] = Self.privacyRemedy(code)
        }
        self.detail = detail
    }

    public static func privacyRemedy(_ code: String) -> JSONValue? {
        let pane: String, capability: String
        switch code {
        case "accessibility_not_trusted", "accessibility_permission_missing":
            pane = accessibilityGrantName; capability = "privacy:accessibility"
        case "screen_recording_not_trusted":
            pane = "Screen Recording"; capability = "privacy:screenRecording"
        default: return nil
        }
        return permissionRemedy(capability, name: pane)
    }

    public static let accessibilityGrantName = ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)) ? "Device Control and Data Access" : "Accessibility"

    public static func permissionRemedy(_ capability: String, name: String,
                                        mode: InlineInteraction.AccessMode? = nil) -> JSONValue {
        var args: [String: JSONValue] = ["capability": .string(capability),
            "why": .string("NativeAgent needs \(name) for this work. Allow?")]
        if let mode { args["mode"] = .string(mode.rawValue) }
        return Repair.remedy(owner: "macOS \(name) grant", nextCall: .object([
            "tool": .string("app"), "input": .object(["action": .string("permissions.request"), "args": .object(args)]),
        ]), tap: "Allow \(name) on the permission card in NativeAgent")
    }
}
