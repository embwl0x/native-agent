import AppKit
import ApplicationServices
import CoreFoundation
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacFourVerbs+Navigation.swift` | `MacFourVerbs`: Launch Services recipient landing, named handler and foreground window evidence, an app or `.app` path bound to the process it opened, which has landed without a window when it has finished launching and its window list was read and is empty, with none on another Space; `openApplication`: go's application opening alone, for an act, always behind, verified landing or none; event-judged arrival, reading just the address while a document is pending, which also hears the app finish launching or quit; a file or web address lands only when its document arrives in the app that received it, its looks bound to that process, said apart from activation and the app's arrival, and an established window that exposes no address ends the wait at the first read |

extension MacFourVerbs {

    @concurrent public func go(_ name: String, app: String? = nil, front: Bool = false, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return MacFourVerbsReply(ok: false, text: "No destination was supplied. Set name to an app, folder, file or link in mac.go.",
                detail: ["error": .string("missing_destination"), "effects": .string("none"),
                    "remedy": .object(["kind": .string("correct_arguments"),
                        "instruction": .string("Supply the intended destination in mac.go args.name."),
                        "next_call": .object(["tool": .string("app"), "input": .object(["find": .string("mac.go")])])])])
        }
        let handler = app?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let handler, handler.isEmpty || Self.webURL(trimmed) == nil && Self.filePath(trimmed) == nil {
            return MacFourVerbsReply(ok: false, text: "Give app with a file path or web URL in name.",
                detail: ["error": .string("invalid_handler"), "effects": .string("none")])
        }
        let reply = await holdingActSerial(sent: nil, turn: turn, context: context) { context in
            switch await self.openGoDestination(trimmed, handler: handler, front: front, placement: Self.goPlacement(front), turn: turn, context: context) {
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
        switch await openAppDestination(trimmed, front: false, placement: Self.goPlacement(false), turn: turn, context: context) {
        case .finished(let reply): return (reply: reply, landed: nil)
        case .accepted(let destination):
            let (reply, landing) = await land(destination, trimmed: trimmed, front: false, turn: turn, context: context)
            let output = Self.object(destination.result.output)
            let elsewhere: Bool
            if case .seen(let hit)? = landing { elsewhere = destination.landed(on: hit) == false } else { elsewhere = false }
            guard reply.ok, !elsewhere, let pid = destination.landingPid,
                  NSRunningApplication(processIdentifier: pid)?.isTerminated == false,
                  let bundle = Self.string(output["bundle_identifier"]) else { return (reply: reply, landed: nil) }
            let launched = output["launched"] == .bool(true)
            if launched { context.windowsBeforeAct?.landed(pid, context: context) }
            return (reply: reply, landed: (bundle: bundle, launched: launched))
        }
    }

    private static func goPlacement(_ front: Bool) -> [String: JSONValue] {
        front ? ["require_front": .bool(true)] : ["background": .bool(true)]
    }

    private func land(_ destination: GoDestination, trimmed: String, front: Bool, turn: Turn, context: MacOperationContext) async
        -> (reply: MacFourVerbsReply, landing: Sighted?) {
        if let reply = prepareGoLanding(destination, front: front) { return (reply: reply, landing: nil) }
        let output = Self.object(destination.result.output)
        let landingPID = (output["process_identifier"]?.integerValue ?? output["pid"]?.integerValue).flatMap(Int32.init(exactly:))
        let landingSignals = MacWaitSignals(effects: effectObserverSource, activation: appActivationSource, pid: landingPID)
        defer { landingSignals.stop() }
        let landing = await observeGoLanding(destination, signals: landingSignals, turn: turn, context: context)
        let reply = goLandingReply(landing, destination: destination, trimmed: trimmed, front: front)
        guard front, reply.ok else { return (reply, landing) }
        return (Self.foreground(reply, landing: landing, destination: destination, context: context), landing)
    }

    private static func foreground(_ reply: MacFourVerbsReply, landing: Sighted, destination: GoDestination,
                                   context: MacOperationContext) -> MacFourVerbsReply {
        var detail = reply.detail
        let pid = destination.boundPid
        let active = pid.flatMap { receiver in MacKeyFront.app().map { $0.pid == receiver } }
        detail["activation_verified"] = active.map(JSONValue.bool) ?? .null
        let state: String
        if destination.isWindowless { state = "windowless" }
        else if active == false { state = "behind" }
        else if active == true, let pid, case .seen(let hit) = landing, hit.pid == pid,
                let window = hit.window?.nativeWindow, hit.window?.pid == pid,
                MacAXExecutionLane.sync({
                    let app = AXUIElementCreateApplication(pid)
                    guard let owner = try? MacCommandWindow.owner(of: app, context: context.with(\.evidence, nil)) else { return false }
                    return CFEqual(owner, window.element)
                }), let standing = MacWindowStanding.read(window, pid: pid, context: context) {
            detail["window_state"] = .string(standing.place.rawValue)
            if standing.place == .inView {
                state = detail["verified"] == .bool(true) ? "visible" : "unconfirmed"
            } else { state = standing.place.rawValue }
        } else { state = "unconfirmed" }
        detail["presentation"] = .string(state)
        if state != "visible", detail["verified"] == .bool(true) {
            detail["verified"] = .bool(false)
            detail["verification"] = .string(MotorVerificationState.unverified.rawValue)
            detail["verification_evidence"] = nil
            detail["landing_reason"] = .string("I couldn't confirm the destination was in view (\(state)).")
        }
        let line = state == "visible" ? "In front on the Mac." : "I can't confirm it's in view (\(state))."
        return MacFourVerbsReply(ok: reply.ok, text: line + " " + reply.text, detail: detail)
    }

    private enum GoOpening {
        case finished(MacFourVerbsReply)
        case accepted(GoDestination)
    }

    private final class GoDestination {
        let result: MacControlResult
        let moved: String
        let landingApp: String?
        let landedOnSelf: Bool
        let verificationDestination: String
        let landingPid: Int32?
        let bundleURL: URL?
        let address: URL?
        let askedAt: Date
        let windowsBefore: Set<Int>
        var opened: Bool { result.action == "open_target" }
        var arrival: DocumentArrival?
        private(set) var isWindowless = false

        init(result: MacControlResult, moved: String, landingApp: String?, landedOnSelf: Bool,
             verificationDestination: String, landingPid: Int32? = nil, bundleURL: URL? = nil,
             address: URL? = nil, askedAt: Date = Date(), windowsBefore: Set<Int> = []) {
            self.result = result
            self.moved = moved
            self.landingApp = landingApp
            self.landedOnSelf = landedOnSelf
            self.verificationDestination = verificationDestination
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
            return runsAskedBundle(NSRunningApplication(processIdentifier: landingPid))
        }

        private func runsAskedBundle(_ app: NSRunningApplication?) -> Bool {
            guard let bundleURL else { return true }
            return app?.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == bundleURL.resolvingSymlinksInPath().standardizedFileURL
        }

        func readWindowless(_ landing: Sighted, context: MacOperationContext) {
            isWindowless = false
            guard address == nil, case .blind(let reply) = landing, MacFourVerbs.windowlessApp(reply.detail), reply.detail["window_state"] == nil,
                  let landingPid, let app = NSRunningApplication(processIdentifier: landingPid), !app.isTerminated, app.isFinishedLaunching,
                  runsAskedBundle(app), MacWindowSurface.listed(landingPid, context)?.isEmpty == true, let present = MacOwnWindows.present() else { return }
            isWindowless = !present.contains { $0.value.pid == landingPid && MacWindowStanding.onAnotherSpace($0.key) != false }
        }

        var wasOnlyRunning: Bool {
            let output = MacFourVerbs.object(result.output)
            return output["launched"] == .bool(false) && output["activated"] == .bool(false)
        }
    }

    private func openGoDestination(
        _ trimmed: String, handler: String?, front: Bool, placement: [String: JSONValue], turn: Turn, context: MacOperationContext
    ) async -> GoOpening {
        let url: URL
        let name: String
        var address = Self.webURL(trimmed)
        if let target = address ?? Self.settingsPaneURL(trimmed) {
            url = target
            name = trimmed
        } else if handler != nil || MacApplications.explicitApplicationURL(named: trimmed) == nil,
                  let path = Self.filePath(trimmed) ?? namedLocationRoots.first(where: {
            $0.lastPathComponent.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            url = path
            name = path.path
            address = path
        } else {
            return await openAppDestination(trimmed, front: front, placement: placement, turn: turn, context: context)
        }
        let result: MacControlResult
        var body = placement
        body["url"] = .string(url.absoluteString)
        body["app"] = handler.map(JSONValue.string)
        let windowsBefore = address == nil ? Set<Int>() : Set(SystemMacVisualObstructionProbe.windows().map(\.number))
        let askedAt = Date()
        do {
            result = try await host.dispatch(action: "open_target", body: body, turn: turn, context: context)
        } catch {
            return .finished(Self.unanswered(error, opening: name, app: nil))
        }
        if let refusal = coveredGoRequest(result) { return .finished(refusal) }
        guard result.ok else {
            let output = Self.object(result.output)
            let words = Self.string(output["message"]) ?? result.error ?? "I couldn't open \(name)."
            let detail = Self.unlanded(Self.operationDetail(result), "I couldn't confirm the open request.")
            return .finished(MacFourVerbsReply(ok: false, text: words, detail: detail))
        }
        let output = Self.object(result.output)
        let app = Self.string(output["bundle_identifier"]) ?? Self.string(output["matched_name"])
        let receiver = Self.string(output["matched_name"]) ?? app
        let moved = "The Mac accepted the request to open \(name)." + (receiver.map { " The receiving app is \($0)." } ?? "")
        return .accepted(GoDestination(result: result, moved: moved, landingApp: app, landedOnSelf: false,
            verificationDestination: trimmed, address: address, askedAt: askedAt,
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
            return .finished(Self.unanswered(error, opening: trimmed, app: trimmed))
        }
        if let refusal = coveredGoRequest(appResult) { return .finished(refusal) }
        guard appResult.ok else {
            if let message = appResult.error, let output = appResult.output.objectValue,
               output["effects"] == .string("occurred") || output["status"] == .string("timeout") {
                return .finished(MacFourVerbsReply(ok: false, text: message,
                    detail: Self.unlanded(Self.operationDetail(appResult), "The app did not answer in time, so its landing was not seen.")))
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
        let moved = front ? "I asked to bring \(trimmed) forward."
            : out["launched"] == .bool(true) ? "Launched \(trimmed) without activating it."
            : "\(trimmed) is already running; its windows were left as they were."
        return .accepted(GoDestination(result: appResult, moved: moved, landingApp: destination,
            landedOnSelf: PersonOnlyWindows.isOwnProcess(landingPid), verificationDestination: destination,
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

    private func prepareGoLanding(_ destination: GoDestination, front: Bool) -> MacFourVerbsReply? {
        let result = destination.result
        let landingApp = destination.landingApp
        let moved = destination.moved
        guard !Task.isCancelled else {
            var detail = Self.operationDetail(result)
            detail["status"] = .string("cancelled")
            detail["error"] = .string("cancelled")
            detail["effects"] = detail["effects"] ?? .string("unknown")
            detail["remedy"] = Self.inspectAppRemedy(landingApp,
                instruction: "Waiting was cancelled after the open or focus request; inspect the receiving app before another action.")
            detail = Self.unlanded(detail, "Waiting was cancelled after the request was sent, so the landing was not read.")
            return MacFourVerbsReply(ok: false,
                text: """
                    Waiting for the app was cancelled. The open or focus request may already have taken effect.
                    """, detail: detail)
        }
        if destination.landedOnSelf {
            var detail = Self.operationDetail(result)
            detail["status"] = .string(front ? "focused" : "running")
            if front {
                detail["presentation"] = .string("unconfirmed")
                detail["verification"] = .string(MotorVerificationState.unverified.rawValue)
                detail["verified"] = .bool(false)
            }
            detail["landing_read"] = .string("not read: mac.look app:\"NativeAgent\" shows my own windows")
            detail = Self.unlanded(detail, "My own window is not read after an open, so the landing was not seen.")
            return MacFourVerbsReply(ok: result.ok,
                text: moved + " mac.look app:\"NativeAgent\" shows my own windows; app (desk.read, mind.inner_state, agent.introspect) my own state.",
                detail: detail)
        }
        if !front, landingApp == nil {
            let detail = Self.unlanded(Self.operationDetail(result), "The Mac did not say which app received the request.")
            return MacFourVerbsReply(ok: true, text: moved + " I couldn't identify the app.", detail: openedGoDetail(detail, front: front))
        }
        return nil
    }

    static var unconfirmedFile: MacFourVerbsReply {
        .init(ok: false, text: "I couldn’t confirm the file in the window I read.", detail: ["error": .string("unconfirmed_file")])
    }

    private func observeGoLanding(
        _ destination: GoDestination, signals landingSignals: MacWaitSignals, turn: Turn, context: MacOperationContext
    ) async -> Sighted {
        let landingApp = destination.landingApp
        var landing = Sighted.blind(destination.address?.isFileURL == true ? Self.unconfirmedFile
            : .init(ok: false, text: "I couldn’t confirm the destination.", detail: [:]))
        if destination.address == nil {
            landing = await sight(part: nil, app: landingApp, pid: destination.boundPid, turn: turn, context: context)
            destination.readWindowless(landing, context: context)
            switch landing {
            case .seen(let first): if destination.landed(on: first) == true { return landing }
            case .blind(let reply):
                if destination.isWindowless ? destination.wasOnlyRunning
                    : landingApp == nil && !Self.windowlessApp(reply.detail) && reply.detail["error"] != .string("no_frontmost_window") { return landing }
            }
        }
        let pid = destination.boundPid
        let signals = landingSignals.isObserving ? landingSignals
            : MacWaitSignals(effects: effectObserverSource, activation: appActivationSource, pid: pid)
        defer { signals.stop() }
        let app = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
        let heard = signals.collector
        let launched = app?.observe(\.isFinishedLaunching) { _, _ in heard.record(.init(kind: "finished_launching", at: Date())) }
        let ended = app?.observe(\.isTerminated) { _, _ in heard.signal() }
        defer {
            launched?.invalidate()
            ended?.invalidate()
        }
        _ = await macSettle("go_landing", signals: signals, patience: 0.5, quiet: destination.isWindowless ? MacThingWatch.quiet : nil) {
            guard !Task.isCancelled else { return false }
            if app?.isTerminated == true { return true }
            if let address = destination.address {
                let (arrival, file) = await documentArrival(of: address, pid: pid, since: destination.askedAt,
                    windowsBefore: destination.windowsBefore, context: context)
                guard let file else {
                    destination.arrival = arrival
                    return arrival == .arrived || arrival == .unreadable
                }
                let binding = MacSightCaptureBinding(frameID: UUID().uuidString, file: file)
                landing = await sight(part: nil, app: landingApp, pid: pid, observed: binding, turn: turn, context: context)
                guard case .seen = landing else { destination.arrival = .awaiting; return false }
                destination.arrival = .arrived
                return true
            }
            landing = await sight(part: nil, app: landingApp, pid: pid, turn: turn, context: context)
            destination.readWindowless(landing, context: context)
            guard case .seen(let hit) = landing else { return false }
            return destination.landed(on: hit) == true
        }
        if let address = destination.address, !address.isFileURL, !Task.isCancelled {
            landing = await sight(part: nil, app: landingApp, pid: pid, turn: turn, context: context)
            destination.arrival = await documentArrival(of: address, pid: pid, since: destination.askedAt,
                windowsBefore: destination.windowsBefore, context: context).0
        }
        return landing
    }

    private func goLandingReply(_ landing: Sighted, destination: GoDestination, trimmed: String, front: Bool) -> MacFourVerbsReply {
        let result = destination.result
        let moved = destination.moved
        let opened = destination.opened
        switch landing {
        case .blind(let reply):
            let arrived = destination.arrival == .arrived || destination.isWindowless
            var detail = Self.landingVerdict(Self.operationDetail(result), landed: arrived ? true : nil, destination: destination)
            if opened { detail = openedGoDetail(detail, front: front) }
            detail["landing_read"] = .string(reply.text)
            return MacFourVerbsReply(ok: true, text: moved + " " + reply.text, detail: detail)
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
            let placement = front ? "" : hit.isFront ? " \(hit.appName ?? trimmed) is in front." : " Nothing came to the front."
            let landed = destination.landed(on: hit)
            var view = hit.detail
            let gaps = Self.object(view["seam"]).filter { key, value in
                key.hasSuffix("_count") && value != .int(0) || key.hasSuffix("_first_error") && value != .null
                    || (key == "complete_window" || key == "covers_modals") && value == .bool(false)
            }
            view["seam"] = gaps.isEmpty ? nil : .object(gaps)
            for key in ["rows_dropped", "controls_dropped", "semantic_targets_omitted"] where view[key] == .int(0) { view[key] = nil }
            if view["renderer_activation"] == .object([:]) { view["renderer_activation"] = nil }
            if view["read_failures"] == .array([]) { view["read_failures"] = nil }
            var detail = Self.landingVerdict(Self.operationDetail(result).merging(view) { current, _ in current },
                landed: landed, destination: destination, seen: hit)
            detail["observed_destination"] = landed.map(JSONValue.bool) ?? .null
            let arrived = landed == true
            let ok = opened || landed != false
            let words: String
            if arrived {
                detail["verification_evidence"] = .string(destination.address != nil ? "fresh_document_match"
                    : destination.landingPid == nil ? "fresh_screen_destination_match" : "fresh_screen_process_match")
                words = destination.address != nil ? "I see \(trimmed) in \(hit.place)." + placement : moved + placement + " I see \(hit.place)."
            } else {
                words = (opened ? "The Mac accepted the request. " : "") + "I see \(hit.place). I couldn't confirm I reached \(trimmed)." + placement
            }
            return MacFourVerbsReply(ok: ok, text: words + "\n" + hit.render,
                detail: opened ? openedGoDetail(detail, front: front) : detail)
        }
    }

    private static func unlanded(_ base: [String: JSONValue], _ reason: String) -> [String: JSONValue] {
        base["effects"] == .string("none") ? base : base.merging(["landing_reason": .string(reason)]) { _, new in new }
    }

    private static func unanswered(_ error: any Error, opening name: String, app: String?) -> MacFourVerbsReply {
        let reply = unknownActionReply(error, operation: "opening \(name)", app: app)
        return MacFourVerbsReply(ok: reply.ok, text: reply.text,
            detail: unlanded(reply.detail, "The request was sent and its answer never came, so the landing was not read."))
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
        if landed != true { detail["landing_reason"] = .string(landingReason(destination.arrival, landed: landed)) }
        return detail
    }

    private static func landingReason(_ arrival: DocumentArrival?, landed: Bool?) -> String {
        switch arrival {
        case .elsewhere?: "The app showed something else: a redirect, or another thing opened."
        case .awaiting?: "The app had not shown it yet when I last read."
        case .unreadable?: "The app gives no address for what it shows, so this could not be checked."
        case .arrived?: "It arrived in the app, but the window I read was not that app's."
        case nil: landed == false ? "The window I read was another place." : "Nothing I read says whether this is the place asked for."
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
