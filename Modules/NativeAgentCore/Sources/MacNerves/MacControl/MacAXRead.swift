import CoreFoundation
// Blueprint: | `MacAXRead.swift` | One AX read epoch with root, focus and observed window identity |

/// Keep tree, focus, window and root in one read epoch so page descent and action identity checks share an anchor.
public struct MacAXRead: Sendable {
    public let snapshot: MacAXTreeSnapshot
    public let app: MacAXAppInfo?
    public let rootTitle: String?
    public let focusPath: [Int]?
    public let root: MacAXElementRef
    public let windowIdentity: MacAXWindowIdentity?
    public let section: String?
    func coversModals(in source: any MacAXElementSource) -> Bool {
        guard section == nil, let native = windowIdentity?.nativeWindow, let ref = (source as? SystemMacAXElementSource)?.element(root) else { return false }
        return CFEqual(native.element, ref) && snapshot.nodes.first?.path == [] && !snapshot.truncated && snapshot.readFailures.isEmpty
            && !snapshot.nodes.contains { node in node.attributes.attributeGaps.contains { $0.hasPrefix("AXRole:") || $0.hasPrefix("AXSubrole:") } }
    }

    public init(
        snapshot: MacAXTreeSnapshot,
        app: MacAXAppInfo?,
        rootTitle: String?,
        focusPath: [Int]?,
        root: MacAXElementRef,
        windowIdentity: MacAXWindowIdentity? = nil,
        section: String? = nil
    ) {
        self.snapshot = snapshot
        self.app = app
        self.rootTitle = rootTitle
        self.focusPath = focusPath
        self.root = root
        self.windowIdentity = windowIdentity
        self.section = section
    }
}
