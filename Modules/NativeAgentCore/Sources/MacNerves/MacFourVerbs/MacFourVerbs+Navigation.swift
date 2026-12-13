import AppKit
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacFourVerbs+Navigation.swift` | `MacFourVerbs`: Launch Services recipient landing, an app or `.app` path bound to the process it opened; event-judged sight when arrival is unconfirmed |

extension MacFourVerbs {

    @concurrent public func go(_ name: String, front: Bool = false, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return MacFourVerbsReply(ok: false, text: "No destination was supplied. Set name to an app, folder, file or link in mac.go.",
                detail: ["error": .string("missing_destination"), "effects": .string("none"),
                    "remedy": .object(["kind": .string("correct_arguments"),
                        "instruction": .string("Supply the intended destination in mac.go args.name."),
                        "next_call": .object(["tool": .string("app"), "input": .object(["find": .string("mac.go")])])])])
        }
        let front = front || PersonOnlyWindows.isShowing
        let placement: [String: JSONValue] = front ? ["require_front": .bool(true)] : ["background": .bool(true)]
        let destination: GoDestination
        switch await openGoDestination(trimmed, front: front, placement: placement, turn: turn, context: context) {
        case .finished(let reply): return reply
        case .accepted(let opening): destination = opening
        }
        if let reply = prepareGoLanding(destination, trimmed: trimmed, front: front) { return reply }
        let result = destination.result
        let output = Self.object(result.output)
        let landingPID = (output["process_identifier"]?.integerValue ?? output["pid"]?.integerValue).flatMap(Int32.init(exactly:))
        let landingSignals = MacWaitSignals(effects: effectObserverSource, activation: appActivationSource, pid: landingPID)
        defer { landingSignals.stop() }
        let landing = await observeGoLanding(destination, signals: landingSignals, turn: turn, context: context)
        return goLandingReply(landing, destination: destination, trimmed: trimmed, front: front)
    }

    private enum GoOpening {
        case finished(MacFourVerbsReply)
        case accepted(GoDestination)
    }

    private final class GoDestination {
        let result: MacControlResult
        var moved: String
        var landingApp: String?
        let landedOnSelf: Bool
        let verificationDestination: String
        let settlesAsynchronously: Bool
        let landingPid: Int32?
        let bundleURL: URL?
        var opened = false

        init(result: MacControlResult, moved: String, landingApp: String?, landedOnSelf: Bool,
             verificationDestination: String, settlesAsynchronously: Bool, landingPid: Int32? = nil, bundleURL: URL? = nil) {
            self.result = result
            self.moved = moved
            self.landingApp = landingApp
            self.landedOnSelf = landedOnSelf
            self.verificationDestination = verificationDestination
            self.settlesAsynchronously = settlesAsynchronously
            self.landingPid = landingPid
            self.bundleURL = bundleURL
        }

        func landed(on hit: Sighting) -> Bool? {
            guard let landingPid else { return MacFourVerbs.destination(verificationDestination, matches: hit) }
            guard hit.pid == landingPid, hit.window?.pid == landingPid else { return nil }
            guard let bundleURL else { return true }
            let owner = NSRunningApplication(processIdentifier: landingPid)?.bundleURL?.resolvingSymlinksInPath().standardizedFileURL
            return owner == bundleURL.resolvingSymlinksInPath().standardizedFileURL
        }
    }

    private func openGoDestination(
        _ trimmed: String, front: Bool, placement: [String: JSONValue], turn: Turn, context: MacOperationContext
    ) async -> GoOpening {
        func opening(_ url: URL) -> [String: JSONValue] { placement.merging(["url": .string(url.absoluteString)]) { _, new in new } }
        var landingApp: String?
        var landedOnSelf = false

        let result: MacControlResult
        var moved: String
        var verificationDestination = trimmed
        var settlesAsynchronously = false
        var landingPid: Int32?
        let bundleURL = MacApplications.explicitApplicationURL(named: trimmed)
        if let url = Self.webURL(trimmed) ?? Self.settingsPaneURL(trimmed) {
            do {
                result = try await host.dispatch(action: "open_target", body: opening(url), turn: turn, context: context)
            } catch {
                return .finished(Self.unknownActionReply(error, operation: "opening \(trimmed)", app: landingApp))
            }
            moved = "The Mac accepted the request to open \(trimmed)."
            settlesAsynchronously = true
        } else if bundleURL == nil, let path = Self.filePath(trimmed) ?? namedLocationRoots.first(where: {
            $0.lastPathComponent.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            do {
                result = try await host.dispatch(action: "open_target", body: opening(path), turn: turn, context: context)
            } catch {
                return .finished(Self.unknownActionReply(error, operation: "opening \(path.path)", app: landingApp))
            }
            moved = "The Mac accepted the request to open \(path.path)."
            verificationDestination = path.path
            settlesAsynchronously = true
        } else {
            do {
                let appResult = try await host.dispatch(
                    action: "focus_app", body: placement.merging(["app": .string(trimmed)]) { _, new in new }, turn: turn, context: context)
                if let refusal = coveredGoRequest(appResult) { return .finished(refusal) }
                if appResult.ok {
                    result = appResult
                    let out = Self.object(appResult.output)
                    verificationDestination = Self.string(out["bundle_identifier"]) ?? trimmed
                    landingApp = verificationDestination
                    landingPid = (out["process_identifier"]?.integerValue ?? out["pid"]?.integerValue).flatMap(Int32.init(exactly:))
                    landedOnSelf = PersonOnlyWindows.isOwnProcess(landingPid)
                    moved = front ? "Switched to \(trimmed)."
                        : out["launched"] == .bool(true) ? "Launched \(trimmed) without activating it."
                        : "\(trimmed) is already running; its windows were left as they were."
                    settlesAsynchronously = true
                } else {
                    return .finished(MacFourVerbsReply(ok: false,
                        text: """
                            I couldn't open \(trimmed): \(appResult.error ?? "the app could not be resolved"). Use an exact installed app name, bundle \
                            identifier or .app path; address a folder by its path.
                            """,
                        detail: Self.operationDetail(appResult)))
                }
            } catch {
                return .finished(Self.unknownActionReply(error, operation: "opening \(trimmed)", app: trimmed))
            }
        }
        return .accepted(GoDestination(result: result, moved: moved, landingApp: landingApp, landedOnSelf: landedOnSelf,
            verificationDestination: verificationDestination, settlesAsynchronously: settlesAsynchronously,
            landingPid: landingPid, bundleURL: bundleURL))
    }

    private func coveredGoRequest(_ result: MacControlResult) -> MacFourVerbsReply? {
        guard let code = result.error, ["display_obstructed", "mac_locked"].contains(code) else { return nil }
        let why = Self.string(Self.object(result.output)["message"]) ?? MacScreenLock.reply
        return MacFourVerbsReply(ok: false, text: "I can't see the screen right now. " + why,
                                 detail: ["error": .string(code), "message": .string(why)])
    }

    private func prepareGoLanding(_ destination: GoDestination, trimmed: String, front: Bool) -> MacFourVerbsReply? {
        let result = destination.result
        var landingApp = destination.landingApp
        var moved = destination.moved
        guard !Task.isCancelled else {
            var detail = Self.operationDetail(result)
            detail["status"] = .string("cancelled")
            detail["error"] = .string("cancelled")
            detail["effects"] = detail["effects"] ?? .string("unknown")
            detail["remedy"] = Self.inspectAppRemedy(landingApp,
                instruction: "Waiting was cancelled after the open or focus request; inspect the receiving app before another action.")
            return MacFourVerbsReply(ok: false,
                text: """
                    Waiting for the app was cancelled. The open or focus request may already have taken effect; inspect the receiving app before continuing.
                    """, detail: detail)
        }
        if let refusal = coveredGoRequest(result) { return refusal }
        if result.action == "open_target" {
            let output = Self.object(result.output)
            landingApp = Self.string(output["bundle_identifier"]) ?? Self.string(output["matched_name"])
            if result.ok, let receiver = Self.string(output["matched_name"]) ?? landingApp {
                moved += " The receiving app is \(receiver)."
            }
        }
        let opened = result.action == "open_target" && result.ok
        destination.landingApp = landingApp
        destination.moved = moved
        destination.opened = opened
        if destination.landedOnSelf {
            var detail = Self.operationDetail(result)
            detail["status"] = .string(front ? "focused" : "running")
            detail["landing_read"] = .string("not read: this app's own window is never read; app (desk.read, mind.inner_state) shows its state")
            return MacFourVerbsReply(ok: result.ok,
                text: moved + " My own window is not read here; app (desk.read, mind.inner_state, agent.introspect) shows my own state.",
                detail: detail)
        }
        if !front, landingApp == nil {
            return MacFourVerbsReply(ok: result.ok, text: result.ok ? moved + " Nothing came to the front."
                : "I couldn't complete the request to go to \(trimmed).",
                detail: opened ? openedGoDetail(Self.operationDetail(result), front: front) : Self.operationDetail(result))
        }
        return nil
    }

    private func observeGoLanding(
        _ destination: GoDestination, signals landingSignals: MacWaitSignals, turn: Turn, context: MacOperationContext
    ) async -> Sighted {
        let landingApp = destination.landingApp
        let settlesAsynchronously = destination.settlesAsynchronously
        var landing = await sight(part: nil, app: landingApp, pid: destination.landingPid, turn: turn, context: context)
        let needsSettlement: Bool
        switch landing {
        case .seen(let first): needsSettlement = destination.landed(on: first) != true
        case .blind(let reply): needsSettlement = landingApp != nil || Self.windowlessApp(reply.detail)
            || reply.detail["error"] == .string("no_frontmost_window")
        }
        if settlesAsynchronously, needsSettlement {
            _ = await macSettle("go_landing", signals: landingSignals, patience: 0.5) {
                guard !Task.isCancelled else { return false }
                landing = await sight(part: nil, app: landingApp, pid: destination.landingPid, turn: turn, context: context)
                guard case .seen(let hit) = landing else { return false }
                return destination.landed(on: hit) == true
            }
        }
        return landing
    }

    private func goLandingReply(_ landing: Sighted, destination: GoDestination, trimmed: String, front: Bool) -> MacFourVerbsReply {
        let result = destination.result
        let moved = destination.moved
        let opened = destination.opened
        switch landing {
        case .blind(let reply):
            if result.ok {
                var detail = Self.landingVerdict(Self.operationDetail(result), landed: nil)
                if opened { detail = openedGoDetail(detail, front: front) }
                detail["landing_read"] = .string(reply.text)
                return MacFourVerbsReply(ok: true, text: moved + " " + reply.text, detail: detail)
            }
            var detail = reply.detail
            detail["navigation"] = .object(Self.operationDetail(result).merging(["ok": .bool(result.ok)]) { _, new in new })
            let ownWindow = reply.detail["status"] == .string("in_process_route")
            if ownWindow { detail["execute_in_process"] = .bool(false) }
            return MacFourVerbsReply(
                ok: false,
                text: "I couldn't confirm that I got to \(trimmed)."
                    + " " + (ownWindow ? "My own window uses app page inspection." : reply.text),
                detail: detail
            )
        case .seen(let hit):
            if let landingPid = destination.landingPid, hit.pid != landingPid {
                var detail = Self.landingVerdict(Self.operationDetail(result), landed: nil)
                detail["observed_destination"] = .null
                return MacFourVerbsReply(
                    ok: result.ok,
                    text: moved + " The screen read belonged to another process, so it is not the landing and is not shown; "
                        + "the opened process's own window could not be read.",
                    detail: opened ? openedGoDetail(detail, front: front) : detail
                )
            }
            let receipt = front ? moved : moved
                + (hit.isFront ? " \(hit.appName ?? trimmed) is in front." : " Nothing came to the front.")
            let landed = destination.landed(on: hit)
            var detail = Self.landingVerdict(Self.operationDetail(result).merging(hit.detail) { current, _ in current }, landed: landed)
            detail["observed_destination"] = landed.map(JSONValue.bool) ?? .null
            if landed == true {
                detail["verification_evidence"] = .string(destination.landingPid == nil ? "fresh_screen_destination_match" : "fresh_screen_process_match")
                return MacFourVerbsReply(
                    ok: true,
                    text: (result.ok ? receipt : "\(trimmed) is in front.") + " Now looking at " + hit.place + ".\n" + hit.render,
                    detail: opened ? openedGoDetail(detail, front: front) : detail
                )
            }
            if opened || (landed == nil && result.ok) {
                return MacFourVerbsReply(
                    ok: true,
                    text: receipt + " The fresh screen is " + hit.place
                        + (landed == nil ? ", but it does not expose enough destination identity to prove the exact landing.\n" : ".\n")
                        + hit.render,
                    detail: opened ? openedGoDetail(detail, front: front) : detail
                )
            }
            return MacFourVerbsReply(
                ok: false,
                text: (result.ok ? "I didn't arrive at \(trimmed)." : "I couldn't complete the request to go to \(trimmed).")
                    + " The fresh screen is " + hit.place + ".\n" + hit.render,
                detail: detail
            )
        }
    }

    private static func landingVerdict(_ base: [String: JSONValue], landed: Bool?) -> [String: JSONValue] {
        var detail = base
        detail["activation_verified"] = base["verified"] ?? .null
        detail["verified"] = .bool(landed == true)
        detail["verification"] = .string((landed == true ? MotorVerificationState.satisfied
            : landed == false ? .failed : .unverified).rawValue)
        return detail
    }

    private func openedGoDetail(_ base: [String: JSONValue], front: Bool) -> [String: JSONValue] {
        var detail = base
        detail["status"] = .string("opened")
        if front { detail["front"] = .string("by Launch Services") }
        return detail
    }

    static func webURL(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else { return nil }
        guard ["http", "https"].contains(scheme), url.host != nil else { return nil }
        return url
    }

    static func settingsPaneURL(_ text: String) -> URL? {
        guard let url = URL(string: text),
              url.scheme?.lowercased() == "x-apple.systempreferences" else { return nil }
        return url
    }

    static func filePath(_ text: String) -> URL? {
        if let url = URL(string: text), url.scheme?.lowercased() == "file" { return url }
        let path = NativeAgentWorkspaceRoot.fileSpelling(text)
        guard path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path)
    }

    static func commonHomeLocationRoots() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Desktop", "Documents", "Downloads", "Pictures"].map {
            home.appendingPathComponent($0, isDirectory: true)
        }
    }

    static func destination(_ requested: String, matches sighting: Sighting) -> Bool? {
        if webURL(requested) != nil || filePath(requested) != nil { return nil }
        if settingsPaneURL(requested) != nil {
            return sighting.bundleIdentifier == "com.apple.systempreferences" ? nil : false
        }
        let wanted = normalize(requested)
        if let bundle = sighting.bundleIdentifier, bundle.lowercased() == requested.lowercased() { return true }
        guard !wanted.isEmpty, let app = sighting.appName.map(normalize) else { return nil }
        return app == wanted
    }

}
