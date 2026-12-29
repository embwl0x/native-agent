import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MacNerves
import AppKit
import Synchronization
// Blueprint: | `ToolHost.swift` | Admitted primitive and nested app-call host; a file an app script carries passes the check a reply's file passes |

struct ToolHost: OwnedProgramHostProfile {
    enum ChildRead: NativeAgentCore.TurnPart { static let unset = false }
    static let primitives = ToolPrimitiveBroker.operations.union(OwnedProgramRunner.hostFilePrimitives)
        .union(["apps.call", "part.call", PartOpenURLRequest.operation])
    static func readOnly(_ candidate: OwnedProgramStore.Candidate, input: JSONValue) -> Bool {
        guard var args = input.objectValue, let verb = args.removeValue(forKey: "verb")?.stringValue,
              let entry = candidate.manifest.objectValue?["answers"]?.objectValue?[verb] else { return false }
        return entry == AbilityStore.hand ? AppActionBinding.declaredBinding(verb)?.readOnly(args: args) == true
            : entry.objectValue?["class"] == .string("read")
    }
    let base: any OwnedProgramToolHost
    let candidate: OwnedProgramStore.Candidate
    let broker: ToolPrimitiveBroker
    var streamRun = ToolPrimitiveBroker.StreamRun()
    let dataRoot: URL
    let openScreenWatch: (@Sendable (MacScreenWatch.Request, Bool) async throws -> MacScreenWatch)?
    var projection = false
    var preview = false
    var readOnly = false
    let admission: @Sendable () async throws -> Void
    private var appTargets: [String: String] {
        var targets: [String: String] = [:]
        for grant in broker.permissions {
            switch grant {
            case .appWrite(let app): targets[app] = readOnly ? "read" : "write"
            case .appRead(let app) where targets[app] == nil: targets[app] = "read"
            default: break
            }
        }
        return targets
    }
    private var readPaths: [String] { JSONValue.stringArray(Parts.fields(Parts.fields(candidate.manifest)["reach"] ?? .null)["readPaths"] ?? .array([])) }
    private func readRefusal(_ operation: String, _ arguments: JSONValue) -> JSONValue? {
        guard readOnly else { return nil }
        let reads = operation == "apps.call" ? AuthoredToolEffects.appReadOnly(Parts.fields(arguments))
            : operation == "part.call" ? childReads(arguments) : ToolPrimitiveBroker.readOnly(operation, arguments)
        return reads ? nil : Self.failure("read_verb", "\(operation) can change something, and this verb is declared read, so it only reads. Nothing ran.",
            effects: "none", execution: "not_run")
    }
    var actionIDs: [String] { candidate.program.dependencies }
    private var modelOnly: Bool { candidate.id == DreamPart.id || candidate.id == MindMemoryJudgment.DigestPart.id }
    var allowsNotebook: Bool {
        !modelOnly && candidate.id != FieldRepairPart.id
    }

    func checkNotebook(_ value: Data?, keyedWrite: Bool) async throws {
        guard !keyedWrite || !readOnly else {
            throw SenseFailure(code: "read_verb", message: "This read verb cannot change keyed notebook entries.")
        }
        try await admission()
        if let value { try await broker.checkNotebook(value) }
    }
    private func declaredDependency(_ id: String) throws -> String? {
        let resolved = try base.canonicalAction(id)
        return try candidate.program.dependencies.first { try base.canonicalAction($0) == resolved }
    }
    var floorReasons: Set<String> { base.floorReasons.union(["undeclared_dependency", "state_changed"]) }
    var scriptKey: String { base.scriptKey }
    func action(_ id: String) throws -> OwnedProgramAction? {
        if projection { return nil }
        guard let action = try base.action(id) else { return nil }
        let permissions = candidate.program.permissions
        return try declaredDependency(id) != nil || AbilityStore.reachActions(permissions).contains(base.canonicalAction(id)) ? action : nil
    }
    func canonicalAction(_ id: String) throws -> String { try base.canonicalAction(id) }
    private func actionAvailabilityError(_ id: String) throws -> OwnedProgramRunner.ScriptError? {
        guard try action(id) != nil else {
            if try declaredDependency(id) != nil, try base.action(id) == nil {
                return .init(reason: "dependency_unavailable", detail: """
                    \(id) is declared by ability \(candidate.id), but is unavailable in this app door. Use app find to inspect it; an authored dependency \
                    may need to be kept or enabled. It was not called.
                    """)
            }
            let declared = Parts.fields(candidate.manifest)["declaredActions"].map { JSONValue.stringArray($0) } ?? candidate.program.dependencies
            let actions = Set(declared + [id]).sorted().map { "\"" + $0 + "\"" }.joined(separator: ", ")
            return .init(reason: "undeclared_dependency",
                detail: "\(id) is not among the actions ability \(candidate.id) declares, so it was not called. "
                + "An action named at run time isn't read off the code: declare it with ability.save {id:\"\(candidate.id)\", actions:[\(actions)]}.")
        }
        return nil
    }
    func doorInput(id: String, given: [JSONValue]) -> Result<[String: JSONValue], OwnedProgramRunner.ScriptError> {
        do {
        if let error = try actionAvailabilityError(id) { return .failure(error) }
        let bound = base.doorInput(id: id, given: given)
        if case .success(let envelope) = bound,
           try canonicalAction(id) == "context.expand",
           let args = envelope["args"]?.objectValue {
            for target in try ContextExpandRoute.delegatedActions(in: args) {
                if let error = try actionAvailabilityError(target) { return .failure(error) }
            }
        }
        if case .success(let envelope) = bound, try canonicalAction(id) == "bot.replies",
           let reference = envelope["args"]?.objectValue?["id"]?.stringValue,
           case .contact? = try? botCorrespondent(reference, definitions: BotDefinitionStore(dataRoot: dataRoot), dataRoot: dataRoot),
           let error = try actionAvailabilityError("agent.read") { return .failure(error) }
        return bound
        } catch { return .failure(.init(reason: "action_catalog_unavailable",
            detail: "The ability's action catalog is unavailable: \(error.localizedDescription). Repair its owner before running this call.")) }
    }
    func opensHomeItem(_ input: [String: JSONValue]) -> Bool { base.opensHomeItem(input) }
    func callArgumentsForEvidence(_ id: String, given: [JSONValue]) throws -> [JSONValue] {
        try base.callArgumentsForEvidence(id, given: given)
    }
    func shownScript(_ source: String) -> String { base.shownScript(source) }
    func evidence(_ receipt: JSONValue) -> OwnedProgramReceiptEvidence { base.evidence(receipt) }
    func receiptField(_ key: String, in receipt: JSONValue) -> JSONValue? { base.receiptField(key, in: receipt) }
    func answer(_ receipt: JSONValue, read: Bool) -> JSONValue { base.answer(receipt, read: read) }
    func answerForm(_ value: JSONValue, input: [String: JSONValue], read: Bool, flatContinuation: JSONValue?) -> OwnedProgramAnswerForm? {
        guard let binding = try? dottedRead(input), binding.action.read else {
            return base.answerForm(value, input: input, read: read, flatContinuation: flatContinuation)
        }
        let receipt = value.objectValue
        var form = base.answerForm(base.answer(value, read: false), input: binding.input, read: read,
                                   flatContinuation: receipt?["next_call"] ?? flatContinuation)
        if let key = form?.covers, receipt?["action"] != nil, receipt?["result"]?.objectValue?[key] != nil {
            form?.valueInResult = true
        }
        return form
    }
    private func dottedRead(_ call: [String: JSONValue]) throws -> (action: OwnedProgramAction, input: [String: JSONValue])? {
        guard call["action"] == nil, let page = call["page"]?.stringValue, page.contains("."),
              let named = try base.action(page) else { return nil }
        let input = call.filter { $0.key.hasPrefix("__") || $0.key == "preview" }
            .merging(["action": .string(page), "args": .object([:])]) { $1 }
        return (named, input)
    }
    private func reads(_ call: [String: JSONValue], turn: Turn?) throws -> Bool {
        guard call["action"] == nil, call["actions"] == nil || call["actions"] == .null,
              call["page"] != nil || call["find"] != nil else { return false }
        return try AppToolExecutor.doorReadOnly(call, turn: turn) != nil
    }
    func validationPerform(_ call: [String: JSONValue], fixture: OwnedProgramFixtures, execution: OwnedProgramExecution) async -> JSONValue {
        do {
            if try reads(call, turn: execution.turn) { return await fixture.reply(call, execution: execution) }
            guard case .string(let id)? = call["action"] else {
                return Self.failure("invalid_args", "A rehearsal call needs an action id.", effects: "none", execution: "not_run")
            }
            if case .failure(let error) = doorInput(id: id, given: [ToolNameAliases.doorCall("app", call)["args"] ?? .object([:])]) {
                var fields = Parts.fields(Self.failure(error.reason, error.detail, effects: "none", execution: "not_run"))
                fields["try_instead"] = error.tryInstead
                return .object(fields)
            }
            if let problem = try base.callProblem(id, given: [.object((call["args"]?.objectValue ?? [:]).mapValues(OwnedProgram.Calls.Argument.value))]) {
                var fields = Parts.fields(Self.failure("invalid_args", "\(id) \(problem).", effects: "none", execution: "not_run"))
                fields["try_instead"] = try await base.callAdvice(id, given: [.value(call["args"] ?? .object([:]))])
                return .object(fields)
            }
        } catch {
            return Self.failure(error, effects: "none", execution: "not_run")
        }
        return await fixture.reply(call, execution: execution)
    }

    func perform(_ call: [String: JSONValue], execution: OwnedProgramExecution) async -> JSONValue {
        if projection { return Self.failure("projection_only", "A face reads only its frozen sources.", effects: "none") }
        if candidate.id == FieldRepairPart.id {
            return Self.failure("undeclared_dependency", "Field repair reads its captured evidence.", effects: "none")
        }
        if modelOnly {
            return Self.failure("undeclared_dependency", "This part reads its captured evidence and calls only its model.", effects: "none")
        }
        var call = call
        if opensHomeItem(call) {
            return Self.failure("home_item_in_script", "A part cannot open a home arrival from inside its own run.", effects: "none")
        }
        if let id = call["action"]?.stringValue,
           case .failure(let error) = doorInput(id: id, given: [ToolNameAliases.doorCall("app", call)["args"] ?? .object([:])]) {
            return Self.failure(error.reason, error.detail, effects: "none")
        }
        do {
        let readsPage = try reads(call, turn: execution.turn)
        if readsPage, let binding = try dottedRead(call), let page = call["page"]?.stringValue {
            guard binding.action.read else {
                return Self.failure("not_a_read", "app.read(\"\(page)\") names an action that changes something; a read never runs it. "
                    + "Call it as its own action, declared, if the ability means to.", effects: "none")
            }
            call = binding.input
        }
        guard try (readsPage && call["action"] == nil) || call["action"]?.stringValue.map({ try action($0) != nil }) == true else {
            return Self.failure("undeclared_dependency", "An ability calls only its declared app actions.", effects: "none")
        }
        if readOnly, let id = call["action"]?.stringValue, let named = try base.action(id),
           !(named.read || named.readOnly(Parts.fields(call["args"] ?? .null))) {
            return Self.failure("read_verb", "\(id) changes something, and this verb is declared read, so it only reads. Nothing ran.", effects: "none")
        }
            try Task.checkCancellation()
            try await admission()
            try Task.checkCancellation()
            let permissions = broker.permissions
            let reach = permissions.contains(.flag(.appDataRead)) || permissions.contains(.flag(.appDataWrite))
                ? (root: dataRoot, write: permissions.contains(.flag(.appDataWrite))) : nil
            var execution = execution
            if var turn = execution.turn { turn.fileReach = reach; execution.turn = turn }
            if preview {
                call["preview"] = .bool(true)
                execution.turn?.doorPreview = .program(candidate.id)
            }
            if call["action"] != nil {
                let broker = self.broker
                let inherited = execution.anatomyScrub
                execution.anatomyScrub = {
                    let parent = await inherited?()
                    let scrub = await broker.anatomyRedactor()
                    let revision = scrub.values.count
                    return .init(text: { text in scrub(parent?.text(text) ?? text) }, isCurrent: {
                        if let parent, !(await parent.isCurrent()) { return false }
                        return await broker.anatomyRedactorIsCurrent(revision)
                    })
                }
            }
            return await base.perform(call, execution: execution)
        } catch {
            return Self.failure(error, effects: "none", execution: "not_run")
        }
    }

    private func childReads(_ arguments: JSONValue) -> Bool {
        guard let (id, input) = try? partRequest(arguments), let named = try? base.action("authored." + id) else { return false }
        return named.read || named.readOnly(Parts.fields(input))
    }

    func primitiveAction(_ operation: String) -> OwnedProgramAction? {
        if operation == "part.call" { return .init(id: operation, page: "tools", read: false, program: true, readOnly: { childReads(.object($0)) }) }
        let files = OwnedProgramRunner.hostFilePrimitives.contains(operation)
        guard Self.primitives.contains(operation) else { return nil }
        let read = ToolPrimitiveBroker.readOperations.contains(operation)
        let space = String(operation.prefix { $0 != "." })
        let page = ["apps.call", PartOpenURLRequest.operation, MacAXQuery.operation].contains(operation) ? "apps" : files ? "files"
            : ["screen", "frame", "hand"].contains(space) ? "screen" : space == "program" ? "shell" : "network"
        return OwnedProgramAction(id: operation, page: page, read: read,
                                  journaled: !ToolPrimitiveBroker.frameOperations.union(ToolPrimitiveBroker.programOperations).contains(operation),
                                  readOnly: { ToolPrimitiveBroker.readOnly(operation, .object($0)) })
    }

    func checkPrimitive(_ operation: String, arguments: JSONValue, fixture: OwnedProgramFixtures?, execution: OwnedProgramExecution) async -> JSONValue? {
        if projection { return Self.failure("projection_only", "A face reads only its frozen sources.", effects: "none") }
        if candidate.id == FieldRepairPart.id {
            return Self.failure("not_declared", "Field repair reads its captured evidence.", effects: "none")
        }
        if modelOnly, operation != "model.call" {
            return Self.failure("not_declared", "This part calls only its model.", effects: "none")
        }
        if let refused = readRefusal(operation, arguments) { return refused }
        do {
            if OwnedProgramRunner.hostFilePrimitives.contains(operation) {
                _ = try PartFileReads.admitted(Parts.fields(arguments)["path"], readPaths: readPaths,
                    permissions: broker.permissions, dataRoot: dataRoot)
            } else if operation == "part.call" {
                _ = try partRequest(arguments)
            } else if operation == PartOpenURLRequest.operation {
                _ = try await checkedOpenURL(arguments, context: execution.macOperation(dataRoot: dataRoot))
            } else if operation == "apps.call" {
                try Task.checkCancellation()
                guard case .object(let args) = arguments, case .string(let bundleID)? = args["bundle_id"],
                      let access = appTargets[bundleID] else {
                    throw SenseFailure(code: "undeclared_target", message: "Declare app_read:<bundle_id> or app_write:<bundle_id> for this target.")
                }
                guard access == "write" || AuthoredToolEffects.appReadOnly(args) else {
                    throw SenseFailure(code: "read_only", message: "A read-declared app refuses modifying or unclassified events.")
                }
                try AppleScriptExecution.checkAppScript(args)
                _ = try await carrying(arguments, execution: execution)
                if !AuthoredToolEffects.appReadOnly(args), let refusal = MacAppActGate.refusal(bundleID: bundleID, throughAppleEvents: true,
                    context: execution.macOperation(dataRoot: dataRoot)) { throw refusal }
            } else {
                var fixtureOwnsStream = false
                if let fixture, OwnedProgramRunner.layeredHostPrimitives.contains(operation), !ToolPrimitiveBroker.streamOpenOperations.contains(operation),
                   let id = Parts.fields(arguments)["id"]?.stringValue {
                    let websocket = operation.hasPrefix("network.websocket.")
                    fixtureOwnsStream = await fixture.ownsStream(id, opening: websocket ? "network.websocket.open" : "fetch.sse.open",
                        reading: websocket ? "network.websocket.receive" : "fetch.sse.next",
                        closing: websocket ? "network.websocket.close" : "fetch.sse.close")
                }
                try await broker.check(operation, arguments: arguments, run: streamRun, fixtureOwnsStream: fixtureOwnsStream)
            }
            return nil
        } catch {
            return Self.failure(error, effects: "none", execution: "not_run")
        }
    }

    private func carrying(_ arguments: JSONValue, execution: OwnedProgramExecution) async throws -> JSONValue {
        guard case .object(var args) = arguments, case .array(let paths)? = args["files"] else { return arguments }
        var admitted: [JSONValue] = []
        for path in paths.compactMap(\.trimmedString) {
            switch await SecurityCenter.fencedAttachment(path, dataRoot: dataRoot, turn: execution.turn) {
            case .success(let file): admitted.append(.string(file.path))
            case .failure(let refusal): throw SenseFailure(code: refusal.reason, message: refusal.detail)
            }
        }
        args["files"] = .array(admitted)
        return .object(args)
    }

    private func checkedOpenURL(_ arguments: JSONValue, context: MacOperationContext) async throws -> (PartOpenURLRequest, URL) {
        try Task.checkCancellation()
        let request = try PartOpenURLRequest(arguments)
        let missing = request.missingAppReach(broker.permissions)
        guard missing.isEmpty else {
            throw Parts.revisionFailure("undeclared_target", "Declare reach.capabilities \(missing.joined(separator: ", ")) to open this app URL.",
                id: candidate.id)
        }
        let matches = try await MacAppIndex.shared.apps(context: context).filter {
            $0.bundleID.flatMap(OpenURLClassification.normalizedBundleID) == request.bundleID
        }
        let installed = MacAppIndex.installed(matches)
        guard !matches.contains(where: \.installationUncertain), installed.count == 1, let target = installed.first else {
            throw SenseFailure(code: "bundle_not_installed", message: "No unique installed Mac app could be verified for \(request.bundleID).")
        }
        let bundleID = try MacAppAnatomy.requireURLScheme(request.scheme, in: target)
        guard !request.needsShellReach(broker.permissions) else {
            throw Parts.revisionFailure("undeclared", "Declare reach.capabilities shell to open this shell-level app URL.", id: candidate.id)
        }
        if let refusal = MacAppActGate.refusal(bundleID: bundleID, context: context) { throw refusal }
        return (request, target.url)
    }

    @MainActor private static func openURL(_ request: PartOpenURLRequest, at target: URL) async throws -> JSONValue {
        try Task.checkCancellation()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = request.activate
        config.addsToRecentItems = false
        config.allowsRunningApplicationSubstitution = false
        do {
            let app = try await NSWorkspace.shared.open([request.url], withApplicationAt: target, configuration: config)
            return receipt(.object(["status": .string("ok"), "bundle_id": .string(request.bundleID), "scheme": .string(request.scheme),
                "open_url_class": .string(request.classification.rawValue), "activated": .bool(request.activate && app.isActive),
                "pid": .int(Int64(app.pid))]), effects: "occurred")
        } catch {
            return failure(error, effects: "unknown", execution: "attempted")
        }
    }

    private func partRequest(_ arguments: JSONValue) throws -> (id: String, input: JSONValue) {
        try Task.checkCancellation()
        let args = Parts.fields(arguments)
        guard !projection, let id = args["id"]?.stringValue, AbilityStore.isAbilityID(id),
              let input = args["input"], case .object = input,
              try input.serializedData(pretty: false).count <= 4 * 1024 * 1024 else {
            throw SenseFailure(code: "bad_input", message: "part.call takes an exact id and a JSON object input of at most 4 MiB.")
        }
        guard try declaredDependency("authored." + id) != nil else {
            throw SenseFailure(code: "undeclared_dependency", message: "Declare authored.\(id) in actions before calling that part.")
        }
        return (id, input)
    }

    func primitive(_ operation: String, arguments: JSONValue, preview: Bool, execution: OwnedProgramExecution) async throws -> JSONValue {
        let answer = try await perform(primitive: operation, arguments: arguments, preview: preview, execution: execution)
        let fields = Parts.fields(answer), input = Parts.fields(arguments)
        if !["not_run", "preview"].contains(fields["execution"]?.stringValue), let result = fields["result"], result != .null,
           let label = AuthoredToolEffects.whose(operation).label(input: input, answer: result) {
            execution.turn?.wordsRead?.bring([label], text: WhoseWords.text(in: result, besides: input))
        }
        return answer
    }

    private func perform(primitive operation: String, arguments: JSONValue, preview: Bool, execution: OwnedProgramExecution) async throws -> JSONValue {
        if let refused = readRefusal(operation, arguments) { return refused }
        if modelOnly, operation == "part.call" {
            return Self.failure("not_declared", "This part calls only its model.", effects: "none")
        }
        if operation == "part.call" {
            do {
                let (id, input) = try partRequest(arguments)
                guard let version = try Parts(root: dataRoot).callIdentity(id, checkingCatalog: true)?.fingerprint else {
                    throw Parts.missing(id)
                }
                var execution = execution
                execution.valueIdentity = (id, version); execution.wake = nil
                execution.turn?[Self.ChildRead.self] = readOnly || childReads(arguments)
                let receipt = await perform(["action": .string("authored." + id), "args": input, "preview": .bool(preview)], execution: execution)
                let result = Parts.callResult(receipt, as: JSONValue.self)
                let fields = Parts.fields(receipt)
                let effects = fields["effects"]?.stringValue ?? Parts.fields(fields["result"] ?? .null)["effects"]?.stringValue ?? "unknown"
                return Self.receipt(try .fromEncodable(result), effects: effects)
            } catch {
                let failure = PartCallResult<JSONValue>.failure(.init(code: error is CancellationError ? "cancelled"
                    : (error as? ToolFailureError)?.code ?? (error as? SenseFailure)?.code ?? "failed", message: error.localizedDescription))
                return Self.receipt(try .fromEncodable(failure), effects: "none")
            }
        }
        if let refused = await checkPrimitive(operation, arguments: arguments, fixture: nil, execution: execution) { return refused }
        if preview, ["model.call", "screen.watch", "screen.next", "network.receive", "program.receive", "network.websocket.receive",
                     "fetch.sse.next", PartOpenURLRequest.operation].contains(operation) {
            return .object(["status": .string("preview"), "effects": .string("none"), "execution": .string("preview"), "result": .null])
        }
        if operation == "model.call" { return try await performPrimitive(operation, arguments: arguments, execution: execution) }
        if ToolPrimitiveBroker.frameOperations.contains(operation) || ["program.receive", "program.close"].contains(operation) {
            let read = ToolPrimitiveBroker.readOnly(operation, arguments)
            let run: @Sendable (OwnedProgramExecution) async throws -> JSONValue = { execution in
                if operation.hasPrefix("program.") {
                    do { try await self.admission() } catch { await self.broker.end(arguments); throw error }
                }
                return Self.receipt(try await self.broker.perform(operation, arguments: arguments, run: self.streamRun, host: self.base, execution: execution,
                    openScreenWatch: self.openScreenWatch), effects: read ? "none" : "occurred")
            }
            do {
                return try await CallBound.run(name: operation, declared: CallBound.declaredSeconds(input: Parts.fields(arguments)),
                    deadlines: execution.deadlines, enclosing: execution.turn?.enclosingCall) { deadlines, call in
                    var bounded = execution
                    bounded.deadlines = deadlines
                    bounded.turn = execution.turn?.with(\.enclosingCall, call)
                    return try await run(bounded)
                }
            } catch let ended where CallBound.ended(ended, name: operation) != nil {
                var receipt = CallBound.ended(ended, name: operation)?.objectValue ?? [:]
                if read { receipt["effects"] = .string("none") }
                receipt["result"] = .null
                return .object(receipt)
            } catch {
                return Self.failure(error, effects: read ? "none" : "unknown", execution: "attempted")
            }
        }
        let effect = AuthoredToolEffects.primitiveEffect(operation, arguments: arguments)
        let args = Parts.fields(arguments)
        if ToolPrimitiveBroker.streamOpenOperations.contains(operation) { await broker.observeStreams() }
        let keptInputFailure = Mutex<String?>(nil)
        let result = await base.admitTool(effect.tool, input: args, execution: execution, effect: {
            try await self.performPrimitive(operation, arguments: arguments, execution: execution) { code in keptInputFailure.withLock { $0 = code } }
        })
                ?? Self.failure(SenseFailure(code: "door_unavailable", message: "A primitive needs the app door's gate chain from a conversation or wake run.",
                    remedy: Repair.reconcile(instruction: """
                        Read ability \(candidate.id) and its recorded effects, then do only the missing work through the gated app door of a conversation \
                        or wake run.
                        """, nextCall: Parts.readCall(candidate.id))), effects: "none", execution: "not_run")
        let keptCode = keptInputFailure.withLock { $0 }
        if operation == "program.send", result.objectValue?["status"] != .string("ok"),
           keptCode == nil || result.objectValue?["failure_code"]?.stringValue != keptCode { await broker.end(arguments) }
        return result
    }

    private func performPrimitive(_ operation: String, arguments: JSONValue, execution: OwnedProgramExecution,
                                  keepingInput: (@Sendable (String) -> Void)? = nil) async throws -> JSONValue {
        var dispatched = false
        do {
            try await admission()
            guard await !broker.closed else { throw CancellationError() }
            if operation == PartOpenURLRequest.operation {
                let (request, target) = try await checkedOpenURL(arguments, context: execution.macOperation(dataRoot: dataRoot))
                return try await Self.openURL(request, at: target)
            }
            let carried = operation == "apps.call" ? try await carrying(arguments, execution: execution) : arguments
            dispatched = true
            let result = if operation == "apps.call" {
                try await AppleScriptExecution().callApp(carried, targets: appTargets, context: execution.macOperation(dataRoot: dataRoot))
            } else if operation == "files.query" {
                try PartFileReads.query(try PartFileReads.admitted(Parts.fields(arguments)["path"], readPaths: readPaths,
                    permissions: broker.permissions, dataRoot: dataRoot), Parts.fields(arguments), room: execution.answerRoom ?? Reach.script)
            } else if operation == "files.mime" {
                try PartFileReads.mime(try PartFileReads.admitted(Parts.fields(arguments)["path"], readPaths: readPaths,
                    permissions: broker.permissions, dataRoot: dataRoot), Parts.fields(arguments), readPaths: readPaths,
                    permissions: broker.permissions, dataRoot: dataRoot)
            } else if operation == "files.names" {
                try PartFileReads.names(try PartFileReads.admitted(Parts.fields(arguments)["path"], readPaths: readPaths,
                    permissions: broker.permissions, dataRoot: dataRoot), Parts.fields(arguments))
            } else { try await broker.perform(operation, arguments: arguments, run: streamRun, host: base, profile: self, execution: execution,
                openScreenWatch: openScreenWatch) }
            if operation == "program.send", let code = result.objectValue?["failure_code"]?.stringValue {
                keepingInput?(code)
                return result
            }
            if operation == "model.call" { return result }
            if operation == "network.accept", result == .object(["pending": .bool(false)]) { return Self.receipt(result, effects: "none") }
            if operation == "apps.call", result.objectValue?["status"] == .string("denied") { return result }
            let read = ToolPrimitiveBroker.readOnly(operation, arguments)
            if ["fetch", "fetch.sse.open"].contains(operation), case .int(let status)? = Parts.fields(result)["status"],
               status == 429 || (500...599).contains(status) {
                let host = Parts.fields(arguments)["url"]?.stringValue.flatMap { URL(string: $0)?.host } ?? "the service"
                var failed = Parts.fields(Self.failure(SenseFailure(code: "http_\(status)", message: """
                    fetch returned HTTP \(status) from \(host). Inspect the service's response in result and its state; for 429 reduce request \
                    rate, for 5xx address the service failure before another request.
                    """, remedy: Repair.reconcile(instruction: """
                    Read the response in result and the service's state before repeating ability \(candidate.id)'s fetch; a modifying request's \
                    effects are uncertain.
                    """, nextCall: Parts.readCall(candidate.id))), effects: read ? "none" : "unknown", execution: "attempted"))
                failed["result"] = result
                return .object(failed)
            }
            let observed = if operation == "apps.call", case .object(let fields) = result, case .string(
                let effects)? = fields["effects"] { effects } else { nil as String? }
            if operation == "apps.call", case .object(let fields) = result, case .string(let state)? = fields["state"] {
                let effects = observed ?? (read || ["needs_consent", "denied", "unavailable"].contains(state) ? "none" : "unknown")
                var refusal: [String: JSONValue] = ["status": .string(effects == "unknown" ? "unknown" : "refused"), "reason": .string(state),
                    "detail": fields["detail"] ?? .string(state), "result": result, "effects": .string(effects)]
                refusal["remedy"] = fields["remedy"]
                return .object(refusal)
            }
            return Self.receipt(result, effects: observed ?? (read ? "none" : "occurred"))
        } catch {
            if let refusal = error as? MacScreenWatch.Refusal {
                return .object(Parts.fields(refusal.receipt).merging(["effects": .string("none")]) { said, _ in said })
            }
            return Self.failure(error,
                effects: !dispatched || ToolPrimitiveBroker.readOnly(operation, arguments) ? "none" : "unknown",
                execution: dispatched ? "attempted" : "not_run")
        }
    }

    static func receipt(_ result: JSONValue, effects: String) -> JSONValue {
        .object(["status": .string("ok"), "effects": .string(effects), "result": result])
    }
    static func failure(_ error: Error, effects: String, execution: String) -> JSONValue {
        if let refusal = error as? MacAppActRefusal { return .object(refusal.fields.merging([
            "effects": .string(effects), "execution": .string(execution)
        ]) { said, _ in said }) }
        let owned = error as? ToolFailureError
        let sense = error as? SenseFailure
        let reason = owned?.failureCode ?? sense?.code ?? (error is CancellationError ? "cancelled" : "world_error")
        var fields = sense?.failureEvidence() ?? Parts.fields(failure(reason, error.localizedDescription,
            effects: owned?.effects.rawValue ?? effects, execution: execution,
            status: owned?.status.rawValue ?? (reason == "cancelled" ? "cancelled" : "failed")))
        fields["effects"] = .string(owned?.effects.rawValue ?? effects)
        fields["execution"] = .string(execution)
        fields["result"] = .null
        fields["failure_code"] = .string(reason)
        if let owned {
            fields.merge(owned.failureEvidence(defaultCode: reason)) { _, owned in owned }
        } else if fields["remedy"] == nil, reason == "cancelled" {
            fields["remedy"] = Repair.terminal(instruction: "The caller cancelled this work; do not resume it without a new request.")
        }
        return .object(fields)
    }

    static func failure(_ reason: String, _ detail: String, effects: String, execution: String? = nil, status: String = "refused") -> JSONValue {
        var fields: [String: JSONValue] = ["status": .string(status), "reason": .string(reason), "detail": .string(detail),
                                         "effects": .string(effects), "result": .null]
        if let execution { fields["execution"] = .string(execution) }
        return .object(fields)
    }
}
