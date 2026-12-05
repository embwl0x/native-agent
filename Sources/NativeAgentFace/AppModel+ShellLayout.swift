import NativeAgentShared
// Blueprint: | `AppModel+ShellLayout.swift` | Checked shell layout selection from the layout face |

extension AppModel {
    var shellLayout: SurfaceLayoutAvailability? {
        face.slot(.layout).select("availability", as: LayoutFace.self) { $0?.availability }
    }
}
