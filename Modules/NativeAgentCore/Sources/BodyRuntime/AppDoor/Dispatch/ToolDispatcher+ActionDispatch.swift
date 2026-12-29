import SenseCore
import MacNerves
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MindCore
// Blueprint: | `ToolDispatcher+ActionDispatch.swift` | Consume exact admission before running the bound handler or scoped courier |

extension SecurityToolAdmission {
    func requireAllowed(_ normalized: [String: JSONValue]) throws {
        let envelope = try decision(for: normalized)
        guard envelope.decision == .allow, envelope.allowed, !envelope.requiresApproval else {
            throw ToolFailureError(envelope.primaryReason, effects: .none, owner: "tool admission", status: .refused)
        }
    }
}

extension ToolDispatcher {
    static func withWebScheme(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = #"^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}(?::\d+)?(?:[/?#]\S*)?$"#
        guard text.range(of: bare, options: [.regularExpression, .caseInsensitive]) != nil else { return raw }
        let host = text.prefix { !":/?#".contains($0) }.lowercased()
        return fileSuffixes.contains(String(host.split(separator: ".").last ?? "")) ? raw : "https://" + text
    }
    private static let fileSuffixes: Set<String> = ["txt", "md", "json", "jsonl", "pdf", "png", "jpg", "jpeg", "gif", "heic",
        "webp", "svg", "swift", "js", "ts", "py", "rb", "rs", "sh", "html", "css", "csv", "tsv", "log", "zip", "gz", "tar",
        "dmg", "pkg", "app", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "key", "pages", "numbers", "mov", "mp3", "mp4",
        "wav", "yaml", "yml", "toml", "xml", "plist", "sql", "db", "rtf", "ipynb"]

    public func dispatch(tool requestedTool: String, input rawInput: [String: JSONValue], surface: String, turn: Turn,
        invocation: ChatToolInvocation) async throws -> JSONValue {
        try await makeGatedToolDispatchClient(tools: self, jobStore: jobStore, fileAccess: turn.fileAccess ?? "auto",
            dataRoot: dataRoot, verifiedSessionId: turn.verifiedSessionID)
            .dispatch(tool: requestedTool, input: rawInput, surface: surface, turn: turn, invocation: invocation)
    }

    public func executeAdmitted(_ admission: consuming SecurityToolAdmission, invocation: ChatToolInvocation) async throws -> JSONValue {
        if let appEnvironment {
            return try await appEnvironment.executeAdmitted(consume admission, client: self, invocation: invocation)
        }
        return try await dispatchAdmitted(consume admission, invocation: invocation, app: nil)
    }

    func dispatchAdmitted(_ admission: consuming SecurityToolAdmission, invocation: ChatToolInvocation,
        app: (environment: AppActionEnvironment, execution: AppActionExecution)?) async throws -> JSONValue {
        let (tool, input, surface, turn) = (admission.tool, admission.input, admission.surface, admission.turn)
        return try await withToolArguments(turn: turn, invocation: invocation, tool: tool, input: input, surface: surface) { input, invocation in
            try admission.requireAllowed(input)
            if let app {
                var execution = app.execution
                execution.invocation = invocation
                return try await app.environment.runWithProgramHost(client: self, tool: tool, input: input, surface: surface, turn: turn,
                    execution: execution) { callTurn, invocation in
                    try await self.runHandler(turn: callTurn, invocation: invocation, tool: tool, input: input, surface: surface)
                }
            }
            return try await MacAppActGate.withAdmission(origin: .currentTurn(turn: turn, surface: surface), dataRoot: dataRoot, turn: turn,
                context: invocation.macContext(dataRoot: dataRoot)) { turn, context in
                ChatToolOutcome.normalizedFailure(try await runHandler(turn: turn, invocation: invocation.serving(mac: context),
                    tool: tool, input: input, surface: surface), tool: tool, throughAppDoor: invocation.appDoor != nil)
            }
        }
    }

    func dispatchCourier(_ call: consuming DesktopConversationTools.ScopedCall, turn: Turn, invocation: ChatToolInvocation) async throws -> JSONValue {
        try await runHandler(turn: turn, invocation: invocation, tool: call.tool, input: call.input, surface: call.surface)
    }

    private func runHandler(turn: Turn, invocation: ChatToolInvocation, tool requestedTool: String, input rawInput: [String: JSONValue],
        surface: String) async throws -> JSONValue {
        let tool = CanonicalToolNameDispatcher.canonical(requestedTool)
        var input = rawInput
        let invocation = invocation.with(\.bodyField, bodyField)
        if ToolCallParser.isIgnorableToolName(tool) {
            return .object([
                "status": .string("ignored"),
                "reason": .string("placeholder_tool_name"),
                "tool": .string(tool),
            ])
        }
        if !usesCanonicalBody, Self.canonicalBodyOnlyToolNames.contains(tool) {
            return .object([
                "status": .string("failed"),
                "effects": .string("none"),
                "reason": .string("canonical_body_unavailable"),
                "detail": .string("\(tool) is not available in this context, so nothing ran."),
                "tool": .string(tool),
            ])
        }
        var deskState: DeskState?
        if Self.deskItemTools.contains(tool) {
            if tool == "desk_wait" {
                try ActionCatalog.catalog.contract("desk_wait").admitHost(input)
            }
            let state = try await DeskStore(dataRoot: dataRoot).liveState()
            deskState = state
            let handle = try resolveDeskHandle(input, in: state)
            input["handle"] = .string(handle)
        }
        if let appTools, executorDescriptors[tool] != nil {
            return try await dispatchContributedTool(appTools, turn: turn, invocation: invocation, tool: tool, input: input, surface: surface)
        }
        if Self.fileAccessGatedToolNames.contains(tool), try await !fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed {
            return builderFullMacRequired(invocation: invocation, tool: tool, input: input)
        }
        if let descriptor = ActionCatalog.current.tools[tool] {
            do {
                return try await descriptor.bound(input, invocation: invocation).run(ActionContext(client: self, turn: turn, invocation: invocation, tool: tool,
                    surface: surface, deskState: deskState, transportMetadata: input.filter { $0.key.hasPrefix("__") }))
            } catch let conflict as DeskHoldConflict { return conflict.refusal() }
        }
        return try await dispatchAuthoredPart(turn: turn, invocation: invocation, tool: tool, input: input, surface: surface)
    }

    func dispatchContributedTool(_ appTools: AppToolExecutor, turn: Turn, invocation: ChatToolInvocation, tool: String,
        input: [String: JSONValue], surface: String) async throws -> JSONValue {
        func execute(_ invocation: ChatToolInvocation) async throws -> JSONValue {
            let scoped = invocation.callExecution
            return try await appTools.execute(tool: tool, input: input, surface: surface, turn: turn, execution: scoped)
        }
        if tool == "app" {
            guard var door = invocation.appDoor else {
                throw ToolFailureError("The app door has no dispatcher. Nothing ran.", effects: .none, owner: "App dispatch")
            }
            let validate = door.validate
            door.validate = { name, arguments, turn, invocation in
                if let refusal = await validate(name, arguments, turn, invocation) { return refusal }
                return await self.fileReadPreviewRefusal(turn: turn, invocation: invocation, tool: name, input: arguments, surface: surface)
            }
            return try await execute(invocation.with(\.appDoor, door))
        }
        return try await execute(invocation)
    }

    func dispatchReadPage(turn: Turn, invocation: ChatToolInvocation, args: ReadPageArgs,
        transportMetadata: [String: JSONValue]) async throws -> JSONValue {
        let full = args.full ?? false
        let find = args.find?.values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? []
        let page: ResearchFetchRecord
        switch args.source {
        case .receipt(let id):
            page = try await pageReader.retainedPage(id, turn: turn)
        case .url(let address):
            let url = Self.withWebScheme(address)
            guard let parsed = URL(string: url),
                  ["http", "https"].contains(parsed.scheme?.lowercased() ?? ""),
                  parsed.host?.isEmpty == false, parsed.user == nil, parsed.password == nil else {
                let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
                let bare = address.hasPrefix("~/") || (address.hasPrefix("/") && !address.hasPrefix("//"))
                if let path = bare ? address : URL(string: address).flatMap({ $0.isFileURL ? $0.path : nil }) {
                    throw AutonomyGateError.toolDenied(reason: "web.read reads web pages, and this is a file on this Mac: files.read with path \(path) reads it.")
                }
                throw AutonomyGateError.toolDenied(reason: "I need a public HTTP(S) URL without credentials for web.read.")
            }
            do { page = try await pageReader.fetchURL(url, turn: turn) }
            catch ResearchClientError.httpStatus(let status) {
                var failure: [String: JSONValue] = ["status": .string("failed"), "reason": .string("http_status"),
                    "http_status": .int(Int64(status)),
                    "url": .string(url), "effects": .string("none"),
                    "message": .string(ResearchClientError.httpStatus(status).localizedDescription)]
                if [404, 410].contains(status) {
                    failure["remedy"] = .object(["kind": .string("inspect"),
                        "instruction": .string("Use a different address or search for the page."), "next_call": .null])
                }
                return .object(failure)
            }
            catch let error as ResearchClientError where error.failureReason != nil {
                return .object(["status": .string("failed"), "reason": .string(error.failureReason!),
                    "url": .string(url), "effects": .string("none"), "message": .string(error.localizedDescription)])
            }
        }
        let fetched = try await page.readJSON(prepare: MemoryStore.search(at: dataRoot), find: find, around: args.around ?? 1, after: args.after ?? 0, full: full)
        let observedURL = page.coverage?.objectValue?["final_url"]?.stringValue ?? page.url
        if case .url = args.source, case .object(let httpFields) = fetched,
           page.coverage?.objectValue?["thin_page"] == .bool(true) {
            return try await readPageThroughBrowser(httpFields: httpFields, find: full ? [] : find, observedURL: observedURL,
                turn: turn, invocation: invocation, args: args)
        }
        guard let host = URL(string: observedURL)?.host ?? URL(string: page.url)?.host else {
            throw ToolFailureError("The HTTP read has no site address.", effects: .none, code: "web_address_missing")
        }
        let corner = SenseCorner.site(host: host.lowercased())
        var senseInput = transportMetadata.merging(args.wire) { _, argument in argument }
        senseInput["__sense_action"] = .string("web.read")
        let result = try await SenseDoor.read(corner: corner, address: observedURL, input: senseInput,
            scope: turn.verifiedSessionID ?? "",
            nativeCorner: .stream(id: "web"),
            operation: invocation.senseOperation(turn: turn),
            raw: { _ in fetched },
            material: { document, _ in
                let reply = ToolResult(document)
                guard case .object(let fields) = document,
                      !(reply.said("failed") && reply.status == fields["status"]?.stringValue) else {
                    throw SenseFailure(code: "source_unavailable", message: "The original reader refused this read.")
                }
                return .pageSnapshot(document)
            })
        return result
    }

    private func readPageThroughBrowser(httpFields: [String: JSONValue], find: [String], observedURL: String,
        turn: Turn, invocation: ChatToolInvocation, args: ReadPageArgs) async throws -> JSONValue {
        func retainingHTTP(reason: String, attempted: Bool, browser: JSONValue? = nil, note: String) -> JSONValue {
            var fields = httpFields
            fields["status"] = .string("partial")
            fields["reason"] = .string(reason)
            fields["text_reader"] = .string("http")
            fields["used_browser"] = .bool(attempted)
            fields["browser_read"] = browser
            fields["reader_note"] = .string(note)
            Self.nameUncovered(browser?.objectValue, in: &fields)
            return .object(fields)
        }
        guard BrowserConnectionMirror.usesChrome else {
            let open = MacApplications.defaultBrowser.map { "mac.go {name:url} opens it in \($0). " } ?? ""
            return retainingHTTP(reason: "thin_page", attempted: false,
                note: "HTTP only. This Mac has no Chrome. " + open + "browser.open uses my own visible window.")
        }
        guard let door = invocation.appDoor else {
            return retainingHTTP(reason: "browser_door_unavailable", attempted: false,
                note: "This call has no Chrome app door. The HTTP text is retained; rendered content remains unknown.")
        }
        var arguments: [String: JSONValue] = ["url": .string(observedURL), "new_tab": .bool(true)]
        if find.count == 1 { arguments["find"] = .string(find[0]) }
        arguments[ReadPageArgs.rawField.name] = args.raw.map(JSONValue.bool)
        arguments[ReadPageArgs.wrongField.name] = args.wrong.map(JSONValue.bool)
        arguments[ReadPageArgs.whyField.name] = args.why.map(JSONValue.string)
        let browser: JSONValue
        do {
            browser = CanonicalToolNameDispatcher.actionResult(try await door.perform("app",
                ["action": .string("chrome.navigate"), "args": .object(arguments)], turn,
                invocation.with(\.frameSource, "direct").with(\.readOccasion, "web.read")), action: "chrome.navigate")
        } catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            return retainingHTTP(reason: "browser_read_unavailable", attempted: true,
                browser: ChatToolOutcome.failure(error: error, tool: "chrome.navigate"),
                note: "Chrome did not return a readable page; its actual failure is attached. The HTTP text is retained.")
        }
        guard case .object(var fields) = browser else {
            return retainingHTTP(reason: "browser_read_unavailable", attempted: true, browser: browser,
                note: "Chrome returned no page envelope. The HTTP text is retained; rendered content remains unknown.")
        }
        let rendered = fields["page"]?.objectValue
        if rendered?["access"]?.objectValue != nil {
            return retainingHTTP(reason: rendered?["reason"]?.stringValue ?? "access_required", attempted: true, browser: browser,
                note: (rendered?["error"]?.stringValue ?? "Chrome shows an access page instead of what was asked for.") + " The HTTP text is retained.")
        }
        guard case .string(let httpText)? = httpFields["text"], var page = rendered, page["snapshot_id"]?.nonemptyString != nil,
              let browserText = page["text"]?.stringValue else {
            return retainingHTTP(reason: "browser_content_unmeasured", attempted: true, browser: browser,
                note: "Chrome supplied no measured readable text. The HTTP text is retained; Chrome's actual page or blocker is attached.")
        }
        if find.count > 1 {
            return retainingHTTP(reason: "thin_page", attempted: true, browser: browser,
                note: "Only the HTTP edition was searched. Chrome’s rendered page is separate in browser_read.")
        }
        let browserCharacters = browserText.lazy.filter { !$0.isWhitespace }.count
        let httpCharacters = httpText.lazy.filter { !$0.isWhitespace }.count
        let foundByHTTP = !find.isEmpty && (httpFields["selection"]?.objectValue?["matching_paragraphs"]?.strictInt64 ?? 0) > 0
        let foundByBrowser = !find.isEmpty && page["find"]?.objectValue?["matched"] == .bool(true)
        let browserIsEmpty = browserCharacters == 0 || ["read_window_empty", "find_not_observed"].contains(page["reason"]?.stringValue ?? "")
        let browserAnswers = foundByHTTP == foundByBrowser ? browserCharacters > httpCharacters : foundByBrowser
        guard !browserIsEmpty, browserAnswers else {
            let reason = browserIsEmpty ? "browser_read_empty"
                : foundByHTTP && !foundByBrowser ? "browser_read_without_match" : "browser_read_not_richer"
            let detail = page["reason"]?.stringValue ?? "No additional readable content was observed in this window."
            return retainingHTTP(reason: reason, attempted: true, browser: browser,
                note: (reason == "browser_read_without_match" ? "The HTTP text holds what was asked for and Chrome's background read does not "
                    : "Chrome's background read did not contain more readable content ")
                    + "(\(browserCharacters) source characters; HTTP \(httpCharacters)). "
                    + "The HTTP text is retained. Chrome: " + detail)
        }
        fields["text"] = page.removeValue(forKey: "text")
        if let status = page["status"] { fields["status"] = status }
        if fields["status"] == nil { fields["status"] = .string("partial") }
        fields["used_browser"] = .bool(true)
        fields["text_reader"] = .string("browser")
        fields["http_read"] = .object(httpFields)
        fields["url"] = page.removeValue(forKey: "url") ?? fields["url"] ?? .string(observedURL)
        fields["title"] = page.removeValue(forKey: "title") ?? fields["title"]
        fields["source_receipt"] = .object(["reader": .string("browser"), "source_id": page["snapshot_id"] ?? .null,
            "document_id": page["document_id"] ?? .null,
            "captured_at": page["captured_at"] ?? .null, "url": fields["url"] ?? .string(observedURL),
            "contents": .string("I keep no file for this snapshot. http_read cites the separate HTTP edition.")])
        fields["reader_note"] = .string(foundByBrowser && !foundByHTTP
            ? "Only Chrome found the words." : "Chrome showed more text.")
        Self.nameUncovered(fields, in: &fields)
        if fields["next"]?.objectValue?["args"] == page["next"] { page["next"] = nil }
        fields["page"] = .object(page)
        return .object(fields)
    }

    private static func nameUncovered(_ browser: [String: JSONValue]?, in fields: inout [String: JSONValue]) {
        guard let browser else { return }
        let page = browser["page"]?.objectValue
        var missing: [String] = []
        if let arriving = page?["still_arriving"]?.stringValue { missing.append("The page was still arriving: " + arriving) }
        if page?["page_moved"] == .bool(true) { missing.append("The page moved during the read.") }
        let neverArrived = browser["outcome"] == .string("timed_out")
        if neverArrived { missing.append("The rendered page did not arrive in the time given; its tab stays open and next reads it if it comes.") }
        if let gaps = page?["gaps"]?.arrayValue, !gaps.isEmpty {
            missing.append("Chrome could not read \(gaps.count) part\(gaps.count == 1 ? "" : "s") of the page; page.gaps names them.")
        }
        if page?["find"]?.objectValue?["matched"] == .bool(false) { missing.append("The words asked for were not seen in the rendered page as far as it was read.") }
        let onward = page?["next"]?.objectValue
        if page?["has_more"] == .bool(true) {
            missing.append("The rendered page goes on past this window" + (onward == nil ? "." : "; next reads on from here."))
        }
        if let tab = browser["tab_left_open"] {
            fields["tab_left_open"] = tab
            if onward != nil || neverArrived || page?["still_arriving"] != nil || page?["snapshot_id"]?.nonemptyString == nil {
                fields["next"] = .object(["action": .string("chrome.snapshot"), "args": .object(onward ?? ["tab_id": tab])])
            }
        }
        if let error = browser["tab_close_error"] { fields["tab_close_error"] = error }
        if !missing.isEmpty { fields["not_covered"] = .string(missing.joined(separator: " ")) }
    }

    func dispatchUserLocation(invocation: ChatToolInvocation, device: String?) async throws -> JSONValue {
        let phoneWhy: String
        do {
            if let fix = try PhoneSenseHistory.freshLocation(dataRoot, device: device) { return fix }
            phoneWhy = "No fresh location from the enabled phone sense was held."
        } catch {
            phoneWhy = "Phone location could not be read: \(error.localizedDescription)."
        }
        let mac = try await MacLocationReader.read(context: invocation.macContext(dataRoot: dataRoot))
        guard !Task.isCancelled, !invocation.expired else { throw invocation.cancellationError }
        if ToolResult(mac).said("ok") { return mac }
        var result: [String: JSONValue] = ["status": .string("unknown"), "effects": .string("none"),
            "result_class": .string(ChatToolOutcome.ExactResultClass.unknown.rawValue),
            "reason": .string("location_unconfirmed")]
        let profileWhy: String
        do {
            let profile = try PersonaCompiler.compileProfile(dataRoot: dataRoot)
            if let home = (profile.extras["home"]?.stringValue).trimmedNonEmpty {
                return try PlaceFix(home: home, source: "saved home in the user profile").read()
            }
            if let zone = profile.extras["timeZone"]?.stringValue, TimeZone(identifier: zone) != nil {
                result["time_zone"] = .string(zone)
                profileWhy = "The user profile has a time zone but no usable home place. The time zone alone cannot locate the user."
            } else {
                profileWhy = "The user profile has no usable home place or time zone."
            }
        } catch {
            profileWhy = "The saved profile could not be read: \(error.localizedDescription)."
        }
        if [.denied, .restricted].contains(SystemPermissionPreflight.status(.location)) {
            return try await macLocationAnswer(mac, invocation: invocation)
        }
        if mac.objectValue?["remedy"] != nil { return mac }
        let macWhy = mac.objectValue?["detail"]?.stringValue ?? "The Mac returned no confirmed location."
        result["detail"] = .string([phoneWhy, macWhy, profileWhy].joined(separator: " "))
        return .object(result)
    }

    func dispatchMacLocation(invocation: ChatToolInvocation) async throws -> JSONValue {
        let held = try await MacLocationReader.read(context: invocation.macContext(dataRoot: dataRoot))
        return try await macLocationAnswer(held, invocation: invocation)
    }

    private func macLocationAnswer(_ held: JSONValue, invocation: ChatToolInvocation) async throws -> JSONValue {
        let reply = ToolResult(held)
        guard !Task.isCancelled, !invocation.expired else { throw invocation.cancellationError }
        guard case .object(let fields) = held, !(reply.said("ok") && reply.status == fields["status"]?.stringValue),
              [.denied, .restricted].contains(SystemPermissionPreflight.status(.location)) else { return held }
        return await Self.requestedInteraction(invocation: invocation, input: [
            "kind": .string("permission"), "target": .string("location"), "mode": .string("read"),
            "why": .string("I need Location Services to read where this Mac is."),
            "decline_consequence": .string("I can ask the paired iPhone for location or use a place you give me.")
        ], dataRoot: dataRoot)
    }

    func dispatchAuthoredPart(turn: Turn, invocation: ChatToolInvocation, tool: String, input: [String: JSONValue], surface: String)
        async throws -> JSONValue {
        if let record = try registryToolRecord(tool) {
            guard case .string(let fingerprint)? = record["codeFingerprint"], !fingerprint.isEmpty else {
                return .object([
                    "status": .string("failed"),
                    "effects": .string("none"),
                    "reason": .string("unsigned_tool"),
                    "tool": .string(tool),
                    "fix": .string("""
                        Part '\(tool)' has no codeFingerprint in its selected abilities/<id>.js file. Read it with ability.read, then keep \
                        it with ability.enable.
                        """),
                ])
            }
            if let gate = try Self.integrationGate(tool: tool, input: input, turn: turn) {
                let allowed = try await macIntegrationPermissionStore.allows(gate.integration, mode: gate.mode)
                if !allowed {
                    return try await Self.macIntegrationDeniedEnvelope(invocation: invocation, integration: gate.integration, mode: gate.mode,
                        store: macIntegrationPermissionStore)
                }
            } else if case .string(let verb)? = input["verb"], case .object(let reach)? = record["reach"],
                      case .array(let paths)? = reach["readPaths"], !paths.isEmpty, !(await fullMacYoloAdmitted(turn: turn, surface: surface)) {
                return ChatToolOutcome.refusedBeforeRunning(.object(["status": .string("failed"), "reason": .string("full_mac_required"),
                    "effects": .string("none"), "detail": .string("""
                        \(verb) reads files outside any app's switch, which needs admitted Full Mac and file-read permission. Check Trust and file \
                        access at the Mac; nothing was read and no card was raised.
                        """)]))
            }
            var partInvocation = invocation.partInvocation(turn: turn, surface: surface)
            partInvocation = Parts.Invocation(host: partInvocation.host, execution: partInvocation.execution,
                arrived: partInvocation.arrived, progressed: partInvocation.progressed,
                openScreenWatch: { request, hands in
                    try await self.openScreenWatch(turn: turn, invocation: invocation, request, hands: hands, surface: surface)
                })
            return try await Parts(root: dataRoot)
                .run(id: tool, input: .object(input.filter { $0.key != "__session_id" }),
                     requiredFingerprint: invocation.valueCall.flatMap { $0.id == tool ? $0.version : nil } ?? fingerprint,
                     invocation: partInvocation)
        }
        throw AutonomyGateError.toolDenied(
            reason: "ToolDispatcher: '\(tool)' is not in the dispatch table"
        )
    }
}
