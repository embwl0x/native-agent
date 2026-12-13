// Blueprint: | `MobileTrustAction.swift` | Trust preset identifiers, labels and Full Mac disclosure shared by the Mac composer and phone Trust page |

public enum MobileTrustAction {
    public enum Preset: String, CaseIterable, Sendable {
        case safe, workMode = "work_mode", builder, fullMac = "full_mac"

        public var title: String {
            switch self {
            case .safe: "Safe"
            case .workMode: "Work mode"
            case .builder: "Builder"
            case .fullMac: "Full Mac"
            }
        }

        public var summary: String {
            switch self {
            case .safe: "Read files; change nothing on your side; no shell or git"
            case .workMode: "Edit approved workspaces; ask before sends or changes on your side; Mac control, shell and git need Full Mac"
            case .builder: "Edit workspaces and ask before writing elsewhere; Mac control, shell and git need Full Mac"
            case .fullMac: "Files anywhere, shell, system control, move or trash; deleting a contact, event or reminder still asks you"
            }
        }
    }

    public static let fullMacMessage = """
    I will be able to read and modify files anywhere, run shell commands, control the system, and move or trash files across app surfaces.

    Workspace actions run autonomously, and access outside workspaces is allowed. Pre-write backups stay on.

    Full Mac does not bypass macOS itself. Documents, Desktop, Downloads, and other protected folders still need their own approval \
    in System Settings → Privacy & Security → \
    Files and Folders (or Full Disk Access) before anything can read them.
    """
}
