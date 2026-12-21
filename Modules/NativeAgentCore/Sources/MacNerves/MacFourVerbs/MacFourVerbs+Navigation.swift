import AppKit
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacFourVerbs+Navigation.swift` | `MacFourVerbs`: Launch Services recipient landing, an app or `.app` path bound to the process it opened; `openApplication`: go's application opening alone, for an act, verified landing or none; event-judged sight when arrival is unconfirmed; a file or web address lands only when its document arrives in the app that received it, its looks bound to that process, said apart from activation and the app's arrival, and an established window that exposes no address ends the wait at the first read |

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
        let reply = await holdingActSerial(sent: nil, context: context) { context in
            switch await self.openGoDestination(trimmed, front: front, placement: Self.goPlacement(front), turn: turn, context: context) {
            case .finished(let reply): return reply
            case .accepted(let destination):
                let reply = await self.land(destination, trimmed: trimmed, front: front, turn: turn, context: context).reply
                guard reply.detail["document_arrival"] == .string(DocumentArrival.arrived.rawValue), let pid = destination.receiverPid else { return reply }
                return MacFourVerbsReply(ok: reply.ok, text: reply.text,
                    detail: reply.detail.merging([MacOwnWindows.arrivedKey: .int(Int64(pid))]) { $1 })
            }
        }
        return reply ?? .init(ok: false, text: "The action was cancelled before it started.", detail: ["error": .string("cancelled")])
    }

    typealias AppOpening = (reply: MacFourVerbsReply, landed: (bundle: String, launched: Bool)?)

    @concurrent func openApplication(_ name: String, turn: Turn, context: MacOperationContext) async -> AppOpening {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let front = PersonOnlyWindows.isShowing
        switch await openAppDestination(trimmed, front: front, placement: Self.goPlacement(front), turn: turn, context: context) {
        case .finished(let reply): return (reply: reply, landed: nil)
        case .accepted(let destination):
            let (reply, landing) = await land(destination, trimmed: trimmed, front: front, turn: turn, context: context)
            let output = Self.object(destination.result.output)
            let elsewhere: Bool
            if case .seen(let hit)? = landing { elsewhere = destination.landed(on: hit) == false } else { elsewhere = false }
            guard reply.ok, !elsewhere, let pid = destination.landingPid,
                  NSRunningApplication(processIdentifier: pid)?.isTerminated == false,
                  let bundle = Self.string(output["bundle_identifier"]) else { return (reply: reply, landed: nil) }
            return (reply: reply, landed: (bundle: bundle, launched: output["launched"] == .bool(true)))
        }
    }

    private static func goPlacement(_ front: Bool) -> [String: JSONValue] {
        front ? ["require_front": .bool(true)] : ["background": .bool(true)]
    }

    private func land(_ destination: GoDestination, trimmed: String, front: Bool, turn: Turn, context: MacOperationContext) async
        -> (reply: MacFourVerbsReply, landing: Sighted?) {
        if let reply = prepareGoLanding(destination, trimmed: trimmed, front: front) { return (reply: reply, landing: nil) }
        let output = Self.object(destination.result.output)
        let landingPID = (output["process_identifier"]?.integerValue ?? output["pid"]?.integerValue).flatMap(Int32.init(exactly:))
        let landingSignals = MacWaitSignals(effects: effectObserverSource, activation: appActivationSource, pid: landingPID)
        defer { landingSignals.stop() }
        let landing = await observeGoLanding(destination, signals: landingSignals, turn: turn, context: context)
        return (reply: goLandingReply(landing, destination: destination, trimmed: trimmed, front: front), landing: landing)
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
        let address: URL?
        let askedAt: Date
        let windowsBefore: Set<Int>
        var opened = false
        var arrival: DocumentArrival?

        init(result: MacControlResult, moved: String, landingApp: String?, landedOnSelf: Bool,
             verificationDestination: String, settlesAsynchronously: Bool, landingPid: Int32? = nil, bundleURL: URL? = nil,
             address: URL? = nil, askedAt: Date = Date(), windowsBefore: Set<Int> = []) {
            self.result = result
            self.moved = moved
            self.landingApp = landingApp
            self.landedOnSelf = landedOnSelf
            self.verificationDestination = verificationDestination
            self.settlesAsynchronously = settlesAsynchronously
            self.landingPid = landingPid
            self.bundleURL = bundleURL
            self.address = address
            self.askedAt = askedAt
            self.windowsBefore = windowsBefore
        }

        var receiverPid: Int32? {
            MacFourVerbs.object(result.output)["process_identifier"]?.integerValue.flatMap(Int32.init(exactly:))
        }

        var boundPid: Int32? { address == nil ? landingPid : receiverPid }

        func landed(on hit: Sighting) -> Bool? {
            if address != nil { return arrival == .arrived && hit.pid != nil && hit.pid == receiverPid ? true : nil }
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
        let result: MacControlResult
        let moved: String
        let askedAt = Date()
        let windowsBefore = Set(SystemMacVisualObstructionProbe.windows().map(\.number))
        var address = Self.webURL(trimmed)
        if let url = address ?? Self.settingsPaneURL(trimmed) {
            do {
                result = try await host.dispatch(action: "open_target", body: opening(url), turn: turn, context: context)
            } catch {
                return .finished(Self.unknownActionReply(error, operation: "opening \(trimmed)", app: nil))
            }
            moved = "The Mac accepted the request to open \(trimmed)."
        } else if MacApplications.explicitApplicationURL(named: trimmed) == nil,
                  let path = Self.filePath(trimmed) ?? namedLocationRoots.first(where: {
            $0.lastPathComponent.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            do {
                result = try await host.dispatch(action: "open_target", body: opening(path), turn: turn, context: context)
            } catch {
                return .finished(Self.unknownActionReply(error, operation: "opening \(path.path)", app: nil))
            }
            moved = "The Mac accepted the request to open \(path.path)."
            address = path
        } else {
            return await openAppDestination(trimmed, front: front, placement: placement, turn: turn, context: context)
        }
        return .accepted(GoDestination(result: result, moved: moved, landingApp: nil, landedOnSelf: false,
            verificationDestination: trimmed, settlesAsynchronously: true, address: address, askedAt: askedAt,
            windowsBefore: windowsBefore))
    }

    private func openAppDestination(
        _ trimmed: String, front: Bool, placement: [String: JSONValue], turn: Turn, context: MacOperationContext
    ) async -> GoOpening {
        let appResult: MacControlResult
        do {
            appResult = try await host.dispatch(
                action: "focus_app", body: placement.merging(["app": .string(trimmed)]) { _, new in new }, turn: turn, context: context)
        } catch {
            return .finished(Self.unknownActionReply(error, operation: "opening \(trimmed)", app: trimmed))
        }
        if let refusal = coveredGoRequest(appResult) { return .finished(refusal) }
        guard appResult.ok else {
            if let message = appResult.error, let output = appResult.output.objectValue,
               output["effects"] == .string("occurred") || output["status"] == .string("timeout") {
                return .finished(MacFourVerbsReply(ok: false, text: message, detail: Self.operationDetail(appResult)))
            }
            return .finished(MacFourVerbsReply(ok: false,
                text: """
                    I couldn't open \(trimmed): \(appResult.error ?? "the app could not be resolved"). Use an exact installed app name, bundle \
                    identifier or .app path; address a folder by its path.
                    """,
                detail: Self.operationDetail(appResult)))
        }
        let out = Self.object(appResult.output)
        let destination = Self.string(out["bundle_identifier"]) ?? trimmed
        let landingPid = (out["process_identifier"]?.integerValue ?? out["pid"]?.integerValue).flatMap(Int32.init(exactly:))
        let moved = front ? "Switched to \(trimmed)."
            : out["launched"] == .bool(true) ? "Launched \(trimmed) without activating it."
            : "\(trimmed) is already running; its windows were left as they were."
        return .accepted(GoDestination(result: appResult, moved: moved, landingApp: destination,
            landedOnSelf: PersonOnlyWindows.isOwnProcess(landingPid), verificationDestination: destination, settlesAsynchronously: true,
            landingPid: landingPid, bundleURL: MacApplications.explicitApplicationURL(named: trimmed)))
    }

    private func coveredGoRequest(_ result: MacControlResult) -> MacFourVerbsReply? {
        if result.error == MacControl.personActive {
            return MacFourVerbsReply(ok: false, text: Self.string(Self.object(result.output)["guidance"]) ?? MacControl.personActive,
                detail: Self.operationDetail(result).merging(["error": .string(MacControl.personActive)]) { _, new in new })
        }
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
            if !result.ok, output["effects"] == .string("unknown") || output["timed_out"] == .bool(true),
               let message = Self.string(output["message"] ?? output["detail"]) {
                return MacFourVerbsReply(ok: false, text: message, detail: Self.operationDetail(result))
            }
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
        var landing = await sight(part: nil, app: landingApp, pid: destination.boundPid, turn: turn, context: context)
        await readArrival(destination, context: context)
        let needsSettlement: Bool
        switch landing {
        case .seen(let first): needsSettlement = destination.landed(on: first) != true
        case .blind(let reply): needsSettlement = landingApp != nil || Self.windowlessApp(reply.detail)
            || reply.detail["error"] == .string("no_frontmost_window")
        }
        if settlesAsynchronously, needsSettlement, destination.arrival != .unreadable {
            _ = await macSettle("go_landing", signals: landingSignals, patience: 0.5) {
                guard !Task.isCancelled else { return false }
                landing = await sight(part: nil, app: landingApp, pid: destination.boundPid, turn: turn, context: context)
                await readArrival(destination, context: context)
                if destination.arrival == .unreadable { return true }
                guard case .seen(let hit) = landing else { return false }
                return destination.landed(on: hit) == true
            }
        }
        return landing
    }

    private func readArrival(_ destination: GoDestination, context: MacOperationContext) async {
        guard let address = destination.address else { return }
        destination.arrival = await documentArrival(of: address, pid: destination.receiverPid, since: destination.askedAt,
            windowsBefore: destination.windowsBefore, context: context)
    }

    private func goLandingReply(_ landing: Sighted, destination: GoDestination, trimmed: String, front: Bool) -> MacFourVerbsReply {
        let result = destination.result
        let moved = destination.moved
        let opened = destination.opened
        switch landing {
        case .blind(let reply):
            if result.ok {
                var detail = Self.landingVerdict(Self.operationDetail(result), landed: destination.arrival == .arrived ? true : nil,
                    destination: destination)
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
            if let boundPid = destination.boundPid, hit.pid != boundPid {
                var detail = Self.landingVerdict(Self.operationDetail(result), landed: nil, destination: destination, seen: hit)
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
            var detail = Self.landingVerdict(Self.operationDetail(result).merging(hit.detail.filter { $0.key != "native_page" }) { current, _ in current },
                landed: landed, destination: destination, seen: hit)
            detail["observed_destination"] = landed.map(JSONValue.bool) ?? .null
            if landed == true {
                detail["verification_evidence"] = .string(destination.address != nil ? "fresh_document_match"
                    : destination.landingPid == nil ? "fresh_screen_destination_match" : "fresh_screen_process_match")
                return MacFourVerbsReply(
                    ok: true,
                    text: (result.ok ? receipt : "\(trimmed) is in front.") + (destination.address != nil ? " It shows \(trimmed)." : "")
                        + " Now looking at " + hit.place + ".\n" + hit.render,
                    detail: opened ? openedGoDetail(detail, front: front) : detail
                )
            }
            if opened || (landed == nil && result.ok) {
                return MacFourVerbsReply(
                    ok: true,
                    text: receipt + " The fresh screen is " + hit.place
                        + (landed == nil ? Self.unprovenLanding(destination.arrival, trimmed: trimmed) : ".\n")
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

    private static func landingVerdict(_ base: [String: JSONValue], landed: Bool?, destination: GoDestination,
                                       seen: Sighting? = nil) -> [String: JSONValue] {
        var detail = base
        detail["activation_verified"] = base["verified"] ?? .null
        detail["verified"] = .bool(landed == true)
        detail["verification"] = .string((landed == true ? MotorVerificationState.satisfied
            : landed == false ? .failed : .unverified).rawValue)
        if let arrival = destination.arrival {
            detail["app_arrived"] = seen.map { JSONValue.bool($0.pid != nil && $0.pid == destination.receiverPid) } ?? .null
            detail["document_arrival"] = .string(arrival.rawValue)
        }
        return detail
    }

    private static func unprovenLanding(_ arrival: DocumentArrival?, trimmed: String) -> String {
        switch arrival {
        case .elsewhere?: ", but what it shows is not \(trimmed) (a redirect, or something else opened), so the exact landing is unconfirmed.\n"
        case .awaiting?: ", but it had not shown \(trimmed) yet when I read it, so the exact landing is unconfirmed.\n"
        default: ", but it does not expose enough destination identity to prove the exact landing.\n"
        }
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
