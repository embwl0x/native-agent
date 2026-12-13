// Blueprint: | `SwiftPackageArgs.swift` | Common SwiftPM command argument contract |

protocol SwiftPackageArgs: DoorArgs {
    var packagePath: String? { get }
    var configuration: String? { get }
    var timeoutSeconds: Int? { get }
    var disableSwiftpmSandbox: Bool? { get }
    var jobs: Int? { get }
    var product: String? { get }
    var target: String? { get }
    var filter: String? { get }
}

extension SwiftPackageArgs {
    var product: String? { nil }
    var target: String? { nil }
    var filter: String? { nil }
}
