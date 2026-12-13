import NativeAgentShared
// Blueprint: | `WorkPane.swift` | Preference names for body-owned Work pane settings; window owns visibility and selection |

extension WorkPaneSnapshot.Preferences {
    static var bodyDefaults: [String: PartFace.Value] {
        [openKey: .bool(false), sidebarsHiddenKey: .bool(false), widthKey: .double(defaultWidth)]
    }
}
