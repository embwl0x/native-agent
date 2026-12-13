import MindCore
import PersistenceCore
// Blueprint: | `SwiftTestArgs.swift` | Declared arguments for `SwiftTestArgs` |

struct SwiftTestArgs: SwiftPackageArgs {
    static let packagePathField = DoorFieldDescriptor.string("package_path", """
        Optional Swift package directory. Defaults to a verified NativeAgent source checkout when present, otherwise the \
        canonical workspace. Active Full Mac may select an ordinary external package directory.
        """)
    static let filterField = DoorFieldDescriptor.string("filter", "Optional SwiftPM --filter regex/specifier.")
    static let timeoutSecondsField = DoorFieldDescriptor.int("timeout_seconds", "Optional. Default 900, max 3600.")
    static let disableSwiftpmSandboxField = ToolDispatcher.swiftPMSandboxField
    static let doorFields = [packagePathField, SwiftBuildArgs.configurationField, filterField, SwiftBuildArgs.jobsField, timeoutSecondsField, disableSwiftpmSandboxField]
    let packagePath: String?
    let configuration: String?
    let filter: String?
    let jobs: Int?
    let timeoutSeconds: Int?
    let disableSwiftpmSandbox: Bool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        packagePath = try door.string(Self.packagePathField)
        configuration = try door.string(SwiftBuildArgs.configurationField)
        filter = try door.string(Self.filterField)
        jobs = try door.int(SwiftBuildArgs.jobsField)
        timeoutSeconds = try door.int(Self.timeoutSecondsField)
        disableSwiftpmSandbox = try door.bool(Self.disableSwiftpmSandboxField)
    }
}
