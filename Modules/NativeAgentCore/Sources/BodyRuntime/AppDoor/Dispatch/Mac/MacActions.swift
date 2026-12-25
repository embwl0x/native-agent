import NativeAgentCore
// Blueprint: | `MacActions.swift` | Assemble Mac descriptors in their declared order |

enum MacActions {}

extension MacActions {
    static let macActions = ([
        locationActions().holding(.own),
        screenshotActions().holding(.own),
        builderActions().holding(.output(of: ["cmd", "args"])),
        systemActions().holding(.own),
        controlReads().holding(.app),
        perceptionActions().holding(.app),
        actActions().holding(.app),
        controlWrites().holding(.app)
    ] as [[ActionDescriptor]]).flatMap { $0 }
}
