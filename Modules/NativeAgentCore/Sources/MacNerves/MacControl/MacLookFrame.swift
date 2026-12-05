import Foundation
import PersistenceCore
// Blueprint: | `MacLookFrame.swift` | Retained percept, screen context and identity evidence |

public struct MacLookFrame: Sendable, Equatable {
    public let frameId: String
    public let capturedAt: Date
    public let appName: String?
    public let bundleId: String?
    public let windowTitle: String?
    public let entries: [String: MacLookFrameEntry]
    // Unrecorded state cannot prove change; retain the observed pid so the act subscribes to the app actually read.
    public let pid: Int32?
    public let focusHandle: String?
    public let hasModal: Bool
    public let modalPath: [Int]?
    public let readouts: [String: MacLookReadoutRecord]
    /// Act resolution and post-act reads target this window or refuse; nil leaves only the pid anchor.
    public let windowIdentity: MacAXWindowIdentity?
    public let caps: MacLookCompileCaps
    /// Identity revalidation and post-action reads retain the sight's scope.
    public let completeWindow: Bool
    public init(
        frameId: String,
        capturedAt: Date,
        appName: String?,
        bundleId: String?,
        windowTitle: String?,
        entries: [String: MacLookFrameEntry],
        pid: Int32? = nil,
        focusHandle: String? = nil,
        hasModal: Bool = false,
        modalPath: [Int]? = nil,
        readouts: [String: MacLookReadoutRecord] = [:],
        windowIdentity: MacAXWindowIdentity? = nil,
        caps: MacLookCompileCaps,
        completeWindow: Bool = false
    ) {
        self.windowIdentity = windowIdentity
        self.readouts = readouts
        self.caps = caps
        self.completeWindow = completeWindow
        self.frameId = frameId
        self.capturedAt = capturedAt
        self.appName = appName
        self.bundleId = bundleId
        self.windowTitle = windowTitle
        self.entries = entries
        self.pid = pid
        self.focusHandle = focusHandle
        self.hasModal = hasModal
        self.modalPath = modalPath
    }
    /// Only rendered affordances mint handles; dropped rows grant no address. A glance mints all and directs callers to look. Only secret verdicts carry into
    /// post-action redaction; shortened strings are not such verdicts.
    static func withheld(_ json: JSONValue?) -> Bool {
        if case .object = json { return true }
        return false
    }
    public static func entries(
        from percept: MacLookPercept,
        rendered: Int? = nil
    ) -> [String: MacLookFrameEntry] {
        var out: [String: MacLookFrameEntry] = [:]
        let shown = rendered.map { Array(percept.affordances.prefix(max(0, $0))) } ?? percept.affordances
        for affordance in shown where !affordance.handle.isEmpty {
            out[affordance.handle] = MacLookFrameEntry(
                handle: affordance.handle,
                path: affordance.path,
                role: affordance.role,
                label: affordance.label,
                frame: affordance.frame,
                value: affordance.value,
                enabled: affordance.enabled,
                ambiguous: affordance.handleAmbiguous,
                ambiguityNote: affordance.handleAmbiguity,
                labelJSON: affordance.labelJSON,
                valueJSON: affordance.valueJSON,
                secret: affordance.secret
                    || withheld(affordance.labelJSON)
                    || withheld(affordance.valueJSON)
            )
        }
        if let focus = percept.focus, let handle = focus.handle, out[handle] == nil {
            out[handle] = MacLookFrameEntry(
                handle: handle,
                path: focus.path,
                role: focus.role,
                label: focus.label,
                frame: nil,
                labelJSON: focus.labelJSON,
                secret: withheld(focus.labelJSON)
            )
        }
        return out
    }
    /// Record every readout for effect diffs; readout history is evidence rather than act authority.
    public static func readoutRecords(from percept: MacLookPercept) -> [String: MacLookReadoutRecord] {
        var out: [String: MacLookReadoutRecord] = [:]
        for readout in percept.readouts {
            let record = MacLookReadoutRecord(
                handle: readout.handle,
                path: readout.path,
                role: readout.role,
                text: readout.text,
                textJSON: readout.textJSON,
                secret: withheld(readout.textJSON)
            )
            if out[record.key] == nil { out[record.key] = record }
        }
        return out
    }
    public static func from(
        percept: MacLookPercept,
        frameId: String,
        capturedAt: Date,
        windowTitle: String?,
        rendered: Int? = nil,
        windowIdentity: MacAXWindowIdentity? = nil,
        caps: MacLookCompileCaps,
        completeWindow: Bool = false
    ) -> MacLookFrame {
        MacLookFrame(
            frameId: frameId,
            capturedAt: capturedAt,
            appName: percept.app?.name,
            bundleId: percept.app?.bundleIdentifier,
            windowTitle: windowTitle,
            entries: entries(from: percept, rendered: rendered),
            pid: percept.app?.processIdentifier,
            focusHandle: percept.focus?.handle,
            hasModal: percept.modal != nil,
            modalPath: percept.modal?.path,
            readouts: readoutRecords(from: percept),
            windowIdentity: windowIdentity,
            caps: caps,
            completeWindow: completeWindow
        )
    }
}
