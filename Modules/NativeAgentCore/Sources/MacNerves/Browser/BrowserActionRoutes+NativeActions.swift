import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `BrowserActionRoutes+NativeActions.swift` | `runBrowserNativeAction` and `stringInput`; previews retain no artifacts |

extension BrowserActionRoutes {
    public func runBrowserNativeAction(
        action: NativeActionRecord,
        dryRun: Bool,
        input: [String: Any],
        dataRoot: URL,
        imageSink: LocalToolImage.Sink?,
        retainRead: (@Sendable (BrowserVisibleCapture) -> Void)?
    ) async throws -> NativeActionReceipt {
        let jsonInput = try NativeActionWire.jsonValueBody(input)
        switch action.id {
        case "browser.open_url", "browser.navigate":
            let url = Self.stringInput(input, "url")
                ?? Self.stringInput(input, "href")
                ?? Self.stringInput(input, "target")
                ?? ""
            let captureSource = ConnectorInputValue.bool(
                jsonInput["captureSource"] ?? jsonInput["capture_source"],
                default: false
            )
            let captureScreenshot = ConnectorInputValue.bool(
                jsonInput["captureScreenshot"] ?? jsonInput["capture_screenshot"],
                default: false
            )
            let run = try await runBrowser(
                url: url,
                dryRun: dryRun,
                captureSource: captureSource,
                captureScreenshot: captureScreenshot,
                dataRoot: dataRoot,
                imageSink: imageSink, retainRead: captureSource || captureScreenshot ? nil : retainRead
            )
            // Core projects both aliases into one receipt; an app-owned append would duplicate browser.navigate.
            return NativeActionReceipt(
                id: run.id,
                actionId: action.id,
                name: action.name,
                kind: action.kind,
                status: run.status,
                dryRun: run.dryRun,
                approvalId: run.approvalId,
                createdAt: run.createdAt,
                url: run.url,
                sourceReceipt: run.sourceReceipt,
                screenshotReceipt: run.screenshotReceipt
            )

        case "browser.read_text", "browser.read_links", "browser.screenshot":
            if dryRun {
                return NativeActionReceipt(id: UUID().uuidString.lowercased(), actionId: action.id,
                    name: action.name, kind: action.kind, status: "dry_run", dryRun: true,
                    createdAt: NativeTimestampFormat.sixDigitUTCOffset(Date()))
            }
            let capture = try await captureCurrentVisibleBrowser(
                readText: action.id == "browser.read_text",
                readLinks: action.id == "browser.read_links",
                screenshot: action.id == "browser.screenshot"
            )
            if action.id != "browser.screenshot" { retainRead?(capture) }
            let receipt: [String: JSONValue]
            switch action.id {
            case "browser.read_text":
                receipt = try await persistBrowserTextCapture(
                    id: "browser-text-\(UUID().uuidString.lowercased())",
                    url: capture.url,
                    text: capture.text ?? "",
                    links: nil,
                    dataRoot: dataRoot
                )
            case "browser.read_links":
                receipt = try await persistBrowserLinksCapture(
                    id: "browser-links-\(UUID().uuidString.lowercased())",
                    url: capture.url,
                    links: capture.links ?? [],
                    dataRoot: dataRoot
                )
            default:
                guard let png = capture.screenshot else {
                    throw NSError(domain: "NativeAgentBrowser", code: -500, userInfo: [
                        NSLocalizedDescriptionKey: "Browser screenshot capture returned no image data"
                    ])
                }
                receipt = try await persistBrowserScreenshotCapture(
                    id: "browser-shot-\(UUID().uuidString.lowercased())",
                    url: capture.url,
                    png: png,
                    dataRoot: dataRoot,
                    imageSink: imageSink
                )
            }
            return try await effects.appendNativeActionReceipt(
                action: action,
                status: "completed",
                dryRun: false,
                output: .object(receipt),
                dataRoot: dataRoot
            )

        default:
            throw NativeActionWire.notImplemented(
                method: "runNativeAction",
                reason: "Swift browser action '\(action.id)' is not implemented",
                followup: "vault://nativeagent/zombie_stub_audit#runNativeAction"
            )
        }
    }

    static func stringInput(_ input: [String: Any], _ key: String) -> String? {
        guard let raw = input[key] else { return nil }
        if let s = raw as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let n = raw as? NSNumber {
            return n.stringValue
        }
        return nil
    }

}
