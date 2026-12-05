import MindCore
import PersistenceCore
// Blueprint: | `SwiftBuildArgs.swift` | Declared arguments for `SwiftBuildArgs` |

struct SwiftBuildArgs: SwiftPackageArgs {
    static let packagePathField = DoorFieldDescriptor.string("package_path", """
        Optional Swift package directory. Defaults to a verified NativeAgent source checkout when present, otherwise the \
        canonical workspace. Active Full Mac may select an ordinary external package directory.
        """)
    static let configurationField = DoorFieldDescriptor.choice("configuration", ["debug", "release"], "Optional. debug or release. Defaults to debug.")
    static let productField = DoorFieldDescriptor.string("product", "Optional product name to build. Mutually exclusive with target.")
    static let targetField = DoorFieldDescriptor.string("target", "Optional target name to build. Mutually exclusive with product.")
    static let jobsField = DoorFieldDescriptor.int("jobs", "Optional SwiftPM --jobs value, clamped 1...64.")
    static let timeoutSecondsField = DoorFieldDescriptor.int("timeout_seconds", "Optional. Default 600, max 3600.")
    static let disableSwiftpmSandboxField = DoorFieldDescriptor.bool("disable_swiftpm_sandbox", """
        Optional. Defaults true so SwiftPM does not invoke its own sandbox-exec inside our outer wrapper (profiles cannot \
        nest). Leave it true; setting it false makes the build fail at manifest compile.
        """).nullable()
    static let doorFields = [packagePathField, configurationField, productField, targetField, jobsField, timeoutSecondsField, disableSwiftpmSandboxField]
    let packagePath: String?
    let configuration: String?
    let product: String?
    let target: String?
    let jobs: Int?
    let timeoutSeconds: Int?
    let disableSwiftpmSandbox: Bool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        packagePath = try door.string(Self.packagePathField)
        configuration = try door.string(Self.configurationField)
        product = try door.string(Self.productField)
        target = try door.string(Self.targetField)
        jobs = try door.numberLiteral(Self.jobsField)?.wire.exactIntegerValue
        timeoutSeconds = try door.numberLiteral(Self.timeoutSecondsField)?.wire.exactIntegerValue
        disableSwiftpmSandbox = try door.bool(Self.disableSwiftpmSandboxField)
    }
}
