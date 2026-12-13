// Blueprint: | `ComposerControlsSnapshot.swift` | Composer control state used for a send |

public struct ComposerControlsSnapshot: Codable, Sendable, Equatable {
    public var openCard: String?
    public var rows: [String]
    public var workPaneClosed: Bool?
    public init(openCard: String?, rows: [String], workPaneClosed: Bool?) {
        self.openCard = openCard
        self.rows = rows
        self.workPaneClosed = workPaneClosed
    }
}
