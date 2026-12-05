// Blueprint: | `AppToolPresentationBinding.swift` | A turn’s attached host and presentation |

public struct AppToolPresentationBinding: Sendable {
    public let host: @MainActor @Sendable () -> (any QuietToolHost)?
    public let presentation: any QuietToolPresentationPort
    public init(host: @escaping @MainActor @Sendable () -> (any QuietToolHost)?, presentation: any QuietToolPresentationPort) {
        self.host = host
        self.presentation = presentation
    }
}
