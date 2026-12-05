// Blueprint: | `QuietSettingsHostProvider.swift` | Resolve the mounted Settings host |

public typealias QuietSettingsHostProvider = @MainActor @Sendable () -> (any QuietSettingsHost)?
