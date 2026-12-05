// Blueprint: | `MacActions.swift` | Assemble Mac descriptors in their declared order |

enum MacActions {}

extension MacActions {
    static let macActions: [ActionDescriptor] =
        locationActions() +
        screenshotActions() +
        builderActions() +
        systemActions() +
        controlReads() +
        perceptionActions() +
        actActions() +
        controlWrites()
}
