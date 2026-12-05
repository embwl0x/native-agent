import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `SwiftToolDispatcher+ToolCatalog.swift` | Built-in inventory, visibility and order |

extension SwiftToolDispatcher {
    public static let alwaysOnCoreNames: Set<String> = [
        "app",
    ]

    /// Read file/git executors. `ParallelToolDispatch` owns concurrency admission; `git_diff` runs alone because working-tree diff can rewrite the index.
    package static let fullMacReadOnlyFileToolNames: [String] = [
        "file_excerpt", "grep",
        "git_status", "git_diff", "git_log", "repo_dirty_summary",
    ]

    static let fullMacWriteFileToolNames: [String] = [
        "write_file", "move_file", "copy_file", "trash_file", "mac_screenshot_save", "mail_save_attachment",
    ]

    package static let fullMacFileToolNames: [String] =
        fullMacReadOnlyFileToolNames + fullMacWriteFileToolNames

    package static let fullMacSystemToolNames: [String] = [
        "system_info", "mac_volume", "remote_node_list",
    ]


    static let fullMacAccessibilityReadToolNames: [String] = [
        "screen", "wait",
    ]

    /// Clipboard needs its own read/write gates: it neither walks AX nor injects input. Both require accessibilityAllowed, active Full Mac and the
    /// accessibility category, rechecked inside MacControl.
    static let macClipboardReadToolNames: [String] = ["clipboard_read"]
    static let macClipboardWriteToolNames: [String] = ["clipboard_write"]
    static let macClipboardToolNames: [String] =
        macClipboardReadToolNames + macClipboardWriteToolNames

    /// Menu reads walk AXMenuBar without opening it; menu_press invokes a handler and needs injection admission.
    static let macMenuReadToolNames: [String] = ["menu"]
    static let macMenuPressToolNames: [String] = ["menu_press"]
    static let macMenuToolNames: [String] = macMenuReadToolNames + macMenuPressToolNames

    /// Whole-document reads use spill paging rather than glance budgets and restore any viewport movement. They need accessibilityAllowed plus fileOpsAllowed
    /// and workspace policy for explicit or AXDocument-derived paths. Keep them separate from injection: they press, type and activate nothing.
    static let macReadToolNames: [String] = ["read"]

    static let activityQueryToolNames: [String] = ["activity_query"]

    static let fullMacAccessibilityInjectionToolNames: [String] = [
        "act", "go",
    ]

    package static func isModelHidden(_ name: String) -> Bool {
        !alwaysOnCoreNames.contains(name)
    }

    /// Retained UI and Studio executors must stay outside the conversational catalog.
    public static func modelVisibleCatalogToolNames(
        _ availableToolNames: Set<String>
    ) -> Set<String> {
        availableToolNames.intersection(alwaysOnCoreNames)
    }

    /// Keep the always-on floor sorted and preserve incoming order for appended tools so advertised prefixes remain stable.
    package struct ToolContractOrdering: Sendable, Equatable {
        package let floor: [String]
        package let appended: [String]

        init(floor: [String], appended: [String]) {
            self.floor = floor
            self.appended = appended
        }

        package var advertised: [String] { floor + appended }

        /// Hash ordered contracts: reordering alone breaks a cached prefix just as adding a row does.
        package var fingerprintSHA256: String {
            let text = floor.joined(separator: "\n")
                + "\n\u{1F}\n"
                + appended.joined(separator: "\n")
            return SHA256Hex.of(Data(text.utf8))
        }
    }

    package static func canonicalToolOrder(_ names: some Sequence<String>) -> ToolContractOrdering {
        var seen = Set<String>()
        let ordered = names.filter { seen.insert($0).inserted }
        return ToolContractOrdering(
            floor: ordered.filter { alwaysOnCoreNames.contains($0) }.sorted(),
            appended: ordered.filter { !alwaysOnCoreNames.contains($0) }
        )
    }

    package static let fullMacBuilderToolNames: [String] = [
        "shell", "bash", "git", "apply_patch",
        "swift_build", "swift_test", "remote_node_execute",
    ]

    // Lifecycle tools share builder policy but keep a separate list so the catalog does not mislabel them as general builders.
    package static let fullMacRestartToolNames: [String] = [
        "restart_app", "install_app",
    ]

    /// Static dispatch cannot vouch for dynamic registration lifecycles; claim only its own executor names.
    package static let nativeToolDescriptors = ActionCatalog.catalog.tools.mapValues(\.toolDescriptor)

    public static let catalogRegisteredToolNames = Set(nativeToolDescriptors.keys)

    public static func catalogBucket(forRegisteredToolNamed name: String) -> ChatToolCatalogBucket? {
        nativeToolDescriptors[name]?.bucket
    }

    public static func macIntegrationAccess(forTool tool: String) -> MacIntegrationAccess? {
        nativeToolDescriptors[ToolNameAliases.canonical(tool)]?.schema.macIntegration
    }

    /// The integration switch a call needs: a built-in's own, or the one a part's answered verb carries from its app reach, whether the verb is named
    /// directly or run as its part with the verb in its input. An unreadable catalog throws; it never means no switch.
    public static func integrationGate(tool: String, input: [String: JSONValue], turn: Turn?, parts: AppActionBinding.PartLookup? = nil) throws -> MacIntegrationAccess? {
        if let native = macIntegrationAccess(forTool: tool) { return native }
        let verb = try AppActionBinding.answeredVerb(tool: tool, input: input, turn: turn, parts: parts) ?? tool
        guard let binding = try AppActionBinding.binding(verb, turn: turn, parts: parts), binding.fixedInput["verb"] == .string(verb) else { return nil }
        return binding.descriptor?.schema.macIntegration
    }

    static func nativeBucket(_ schema: LLMToolSchema) -> ChatToolCatalogBucket {
        let name = schema.name
        if Self.fullMacBuilderToolNames.contains(name)
            || Self.fullMacRestartToolNames.contains(name) {
            return .shell
        }
        if Self.standardFileToolNames.contains(name) || Self.fullMacFileToolNames.contains(name) {
            return .fileOps
        }
        if Self.fullMacSystemToolNames.contains(name) {
            return .system
        }
        if Self.fullMacAccessibilityReadToolNames.contains(name)
            || Self.fullMacAccessibilityInjectionToolNames.contains(name)
            || Self.macClipboardToolNames.contains(name) || Self.macMenuToolNames.contains(name)
            || Self.macReadToolNames.contains(name) {
            return .macControl
        }
        if schema.macIntegration != nil || name == "work_context" {
            return .macIntegration
        }
        return .core
    }

    private static let standardFileToolNames: Set<String> = [
        "read_file", "list_dir", "file_info", "write_file", "move_file", "copy_file", "trash_file", "mail_save_attachment",
    ]

}
