import MacNerves
import Foundation
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `ToolsFacade+CapabilityActions.swift` | Mac actions and browser previews use canonical routes; a Mac action publishes its receipt |

extension ToolsFacade {
    public func runNativeAction(_ action: NativeActionRecord, dryRun: Bool, trust: TrustFacade,
        browser: BrowserActionRoutes) async throws -> NativeActionReceipt {
        if dryRun {
            guard action.dryRunAvailable != false else {
                throw PartCallError(code: "dry_run_unavailable", message: "I can't preview this action.")
            }
        } else if action.requiresApproval != false {
            let policy = try await trust.load()
            if let reason = CapabilitiesFace.nativeGate(action, fullMac: TrustAccessModeCapabilityCatalog.fullMacGrantIsActive(policy)) {
                throw PartCallError(code: "approval_required", message: reason)
            }
        }
        let turn = Turn(dataRoot: dataRoot).with(\.envelope, .personOnMac("mac_ui:native_action:" + action.id))
        let receipt = try await NativeActionRoutes.runNativeAction(id: action.id, dryRun: dryRun, input: [:], dataRoot: dataRoot,
            browser: browser, turn: turn, execution: .init(invocation: .init(), deadlines: .init(), turnWork: .init()))
        _ = await refreshNativePower()
        return receipt
    }

    public func previewBrowser(using browser: BrowserActionRoutes) async throws -> BrowserRun {
        guard !browserPreviewing else {
            throw PartCallError(code: "already_running", message: "I'm already checking the web address.")
        }
        browserPreviewing = true
        defer { browserPreviewing = false }
        return try await browser.runBrowser(url: "https://example.com", dryRun: true,
            captureSource: false, captureScreenshot: false, dataRoot: dataRoot, imageSink: nil, retainRead: nil)
    }
}
