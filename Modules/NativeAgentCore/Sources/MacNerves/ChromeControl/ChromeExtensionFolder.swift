import Foundation
import PersistenceCore
import NativeAgentCore
import DeskCore
import NativeAgentShared
// Blueprint: | `ChromeExtensionFolder.swift` | `ChromeExtensionFolder`; Checked staged setup and registered-host refresh. |

public enum ChromeExtensionFolder {
    package static var setupIssue: String? {
        guard !BrowserConnectionMirror.usesChrome else { return nil }
        return "I can’t find Google Chrome on this Mac. I can still read links and work in your browser with Mac access."
    }

    public static var bundled: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("NativeAgentChrome", isDirectory: true)
    }

    public static var visible: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(InstallPaths.current.name("NativeAgent") + " Chrome Extension", isDirectory: true)
    }

    public static func isComplete(_ folder: URL) -> Bool {
        var seen = ChromeExtensionFiles.Seen()
        return (try? ChromeExtensionFiles.object(folder.appendingPathComponent("manifest.json")))
            .flatMap { ChromeExtensionFiles.codeDigest(folder: folder, manifest: $0, seen: &seen) } != nil
    }

    @discardableResult
    public static func prepare() throws -> URL {
        guard let bundled, isComplete(bundled) else {
            throw ToolFailureError("The bundled Chrome extension is incomplete.", effects: .none,
                owner: "NativeAgent app bundle / NativeAgentChrome",
                instruction: """
                    Tell the user: this copy of NativeAgent has an incomplete bundled Chrome extension. Preserve saved data and all Trust and macOS \
                    grants.
                    """)
        }
        let fm = FileManager.default
        let destination = visible
        if isComplete(destination), fm.contentsEqual(atPath: bundled.path, andPath: destination.path) { return destination }
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent("." + destination.lastPathComponent + ".incoming-" + UUID().uuidString, isDirectory: true)
        do {
            try fm.copyItem(at: bundled, to: staging)
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: staging)
            } else {
                try fm.moveItem(at: staging, to: destination)
            }
            return destination
        } catch {
            var reason = error.localizedDescription
            do { try fm.removeItem(at: staging) }
            catch let cleanup as NSError where cleanup.domain == NSCocoaErrorDomain && cleanup.code == NSFileNoSuchFileError {}
            catch let cleanup { reason += "; staging cleanup failed at \(staging.path): \(cleanup.localizedDescription)" }
            throw ToolFailureError("Could not copy the Chrome extension: \(reason)", effects: .none,
                owner: destination.path,
                instruction: """
                    Ask the user to repair file access from \(bundled.path) to \(destination.path), preserving existing bytes and all Trust and macOS \
                    grants; then run chrome.setup.
                    """)
        }
    }

    public static func refreshIfPresent() {
        guard FileManager.default.fileExists(atPath: visible.path),
              ChromeNativeHostRegistration.ownsOrUnclaimed() else { return }
        do { try prepare() }
        catch { nativeLog("[chrome] %@", error.localizedDescription) }
    }

    @concurrent public static func setUp(chrome: ChromeControlRuntime, dataRoot: URL, origin: SecurityOriginContext, turn: Turn,
        context: MacOperationContext) async throws -> URL {
        func require(_ reply: MacFourVerbsReply) throws {
            guard !reply.ok else { return }
            let remedy: [String: JSONValue] = if case .object(let value)? = reply.detail["remedy"] { value } else { [:] }
            let owner: String = if case .string(let value)? = remedy["owner"] { value } else { "Chrome / extensions setup" }
            let tap: String? = if case .string(let value)? = remedy["tap"] { value } else { nil }
            let next = remedy["next_call"] ?? .object(["tool": .string("app"), "input": .object([
                "action": .string("mac.look"), "args": .object(["app": .string("com.google.Chrome")])])])
            throw ToolFailureError(reply.text, effects: reply.detail["effects"] == .string("none") ? .none : .unknown, owner: owner,
                nextCall: try next.serialize(pretty: false), tap: tap,
                personDecides: remedy["kind"] == .string("person_decides"))
        }
        await chrome.reconcilePolicy( context: context)
        var status = await chrome.setupConnectionStatus( context: context)
        try require(.init(ok: status.enabled, text: status.pause?.localizedDescription ?? "Chrome control is off or unavailable in Trust.",
            detail: ["remedy": status.diagnostics["remedy"] ?? .null, "effects": .string("none")]))
        if let issue = setupIssue { throw ToolFailureError(issue, effects: .none) }
        let folder = try prepare()
        status = await chrome.setupConnectionStatus(fresh: true, context: context)
        if status.state == .connected, await chrome.acceptedExtensionMatchesShipped == true { return folder }
        let current = context.driver
        let driver: MacDriverBinding
        if let current { driver = current }
        else { driver = try await MacAttentionSessionStore.shared.bindDriver() }
        return try await context.holding(\.driver, driver) { context in
            defer { if current == nil { driver.cancel() } }
            let hands = MacFourVerbs(host: makeMacControl(
                policyProvider: TrustCenterMacControlPolicyProvider(dataRoot: dataRoot, operatorOrigin: origin),
                auditDataRoot: dataRoot))
            func developerMode() async throws -> [String] {
                let seen = await hands.screen(app: "com.google.Chrome", structured: true, turn: turn, context: context)
                try require(seen)
                let rows: [JSONValue] = if case .object(let controls)? = seen.detail["controls"],
                    case .array(let rows)? = controls["affordances"] { rows } else { [] }
                return rows.compactMap { row -> String? in
                    guard case .object(let value) = row, value["label"] == .string("Developer mode"),
                          case .string(let state)? = value["state"] else { return nil }
                    return state
                }
            }
            let awaited = status.state != .connected && status.diagnostics["extension_path"]?.stringValue != nil
            try require(await hands.go("com.google.Chrome", front: true, turn: turn, context: context))
            if awaited, try await chrome.connects(within: 35, context: context) { return folder }
            var toggles = try await developerMode()
            if toggles.isEmpty {
                try require(await hands.act(verb: "click", target: "Window > Extensions", app: "com.google.Chrome", turn: turn, context: context))
                try require(await hands.wait(until: "Developer mode", seconds: 15, turn: turn, context: context))
                toggles = try await developerMode()
            }
            guard toggles.count == 1, let state = toggles.first,
                  ["checked", "unchecked", "on", "off"].contains(state) else {
                throw ToolFailureError("Chrome did not report whether Developer mode is on.", effects: .occurred,
                    owner: "Chrome / extensions page", nextCall: ToolFailureError.call("app", [
                        "action": .string("mac.look"), "args": .object(["app": .string("com.google.Chrome")])]))
            }
            if state == "unchecked" || state == "off" {
                try require(await hands.act(verb: "click", target: "Developer mode", app: "com.google.Chrome", turn: turn, context: context))
            }
            try require(await hands.act(verb: "click", target: "Load unpacked", app: "com.google.Chrome", turn: turn, context: context))
            try require(await hands.act(verb: "key", target: "", app: "com.google.Chrome", steps: [
                .init(verb: "key", target: "cmd+shift+g"),
                .init(verb: "type", target: "focused field", text: folder.path),
                .init(verb: "key", target: "return"),
            ], turn: turn, context: context))
            let selectedAt = Date()
            try require(await hands.act(verb: "click", target: "Select", app: "com.google.Chrome", turn: turn, context: context))
            try await chrome.verifySetup(since: selectedAt, context: context)
            return folder
        }
    }
}
