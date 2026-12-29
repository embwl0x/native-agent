import Foundation
import Darwin
import PersistenceCore
import NativeAgentCore
// Blueprint: | `SenseHelperProcess.swift` | Sense helper request framing, admission, reply service and settlement |

actor SenseHelperProcess {
    struct Pending {
        let id: Int
        let events: AsyncThrowingStream<JSONValue, Error>.Continuation
        var worker: Task<SenseOutcome, Never>?
        var settlement: Task<SenseOutcome, Never>?
        var interruption: SenseFailure?
        var returnedActions: [JSONValue] = []
    }
    let record: SenseRecord
    let dataRoot: URL
    private let script: String
    let notebook: URL
    let selection: String
    private let slot: String
    let apps: (@Sendable (JSONValue, [String: String], SenseReadOperation) async throws -> JSONValue)?
    let transport: OwnedProgramProcess
    private let onExit: @Sendable (SenseFailure?) async -> Void
    private let onSettled: @Sendable () async -> Void
    let onSourceChange: @Sendable () -> Void
    private var nextID = 0
    private(set) var pending: Pending?
    private(set) var stopped = false
    var watchSettled = false {
        didSet {
            if watchSettled != oldValue { NotificationCenter.default.post(SenseNewsBoard.PresentationDidChange()) }
        }
    }
    var lastAppObservation: JSONValue?
    var lastSkippedFileLinks = 0
    var sourceUnavailable = false
    private(set) var sourceAddress: String?
    var sourceFile: String?
    private var sourceTab: String?
    var observation: Task<Void, Never>?
    var fileObservationEvents: FileChangeEvents?
    var fileObservationFailure: SenseFailure?
    var pendingChange: SenseMaterial?
    var observedSource: (any SenseSourceProvider)?
    var observationGeneration = UUID()
    private var pendingDone = ScopedWaiter()
    private var reader: Task<Void, Never>?
    private var termination: Task<SenseFailure?, Never>?
    private var idleHolds = 0

    init(record: SenseRecord, dataRoot: URL, script: String, notebook: URL, scratch: URL, helper: URL,
         profile: String, limits: HelperSenseRunner.Limits, selection: String, slot: String, initialAddress: String?,
         apps: (@Sendable (JSONValue, [String: String],
             SenseReadOperation) async throws -> JSONValue)?,
         onSourceChange: @escaping @Sendable () -> Void,
         onSettled: @escaping @Sendable () async -> Void,
         onExit: @escaping @Sendable (SenseFailure?) async -> Void) throws {
        self.record = record; self.dataRoot = dataRoot; self.script = script; self.notebook = notebook
        self.selection = selection; self.slot = slot
        self.onExit = onExit; self.onSettled = onSettled
        self.onSourceChange = onSourceChange
        self.sourceAddress = initialAddress
        self.apps = apps
        transport = try OwnedProgramProcess(helper: helper, profile: profile, scratch: scratch, memoryBytes: limits.memoryBytes)
    }

    private var isSite: Bool { if case .site = record.corner { true } else { false } }
    var isFile: Bool { if case .fileKind = record.corner { true } else { false } }

    func fileWatchRefusal(_ cause: SenseFailure, path: String? = nil) -> SenseFailure {
        guard !["file_watch_unavailable", "cancelled"].contains(cause.code) else { return cause }
        return SenseSourceChange.fileWatchRefusal(at: path ?? sourceFile ?? sourceAddress ?? record.corner.key, cause: cause)
    }

    private var requiresWatchSubscription: Bool {
        switch record.corner {
        case .app, .fileKind: true
        default: false
        }
    }

    func startWatching(source: any SenseSourceProvider) async -> SenseOutcome {
        if watchSettled { return .acted(.null, SenseProvenance(record: record)) }
        return await request(.watch, source: source, operation: .init(turn: nil, passive: true))
    }

    func requestFollowing(_ request: SenseRequest, source: any SenseSourceProvider,
                          operation: SenseReadOperation) async -> (outcome: SenseOutcome, watchFailure: SenseFailure?, following: Bool) {
        idleHolds += 1
        let outcome = await self.request(request, source: source, operation: operation)
        var watchFailure: SenseFailure?
        if case .page = outcome {
            if case .failed(let failure) = await startWatching(source: source) { watchFailure = failure }
            else if isFile, !isFollowing() {
                watchFailure = .init(code: "source_unavailable", message: "The file observation ended before following could be confirmed.")
            }
        }
        idleHolds -= 1
        Task { await onSettled() }
        return (outcome, watchFailure, isFollowing())
    }

    func request(_ request: SenseRequest, source: any SenseSourceProvider,
                 operation: SenseReadOperation,
                 changed: SenseMaterial? = nil, eventRoute: SenseNewsBoard.ViewRoute? = nil) async -> SenseOutcome {
        let isEvent = if case .event = request { true } else { false }
        let operation = request == .watch || isEvent ? operation.observing() : operation
        let perform = operation.perform
        while !stopped, pending != nil, !Task.isCancelled {
            let done = pendingDone
            await done.park(budget: .init(deadline: operation.deadline))
            if operation.deadline.map({ ContinuousClock.now >= $0 }) == true {
                return .failed(SenseFailure(code: "timeout", message: "This sense call's wait ended before the previous call settled; it did not run."))
            }
        }
        if operation.deadline.map({ ContinuousClock.now >= $0 }) == true {
            return .failed(SenseFailure(code: "timeout", message: "This sense call's deadline ended before it could run."))
        }
        guard !stopped, !Task.isCancelled else {
            return .failed(SenseFailure(code: stopped ? "crashed" : "busy", message: "Sense helper is unavailable or already answering."))
        }
        if reader == nil { startReader() }
        if isSite, case .read = request {
            resetObservation()
        }
        nextID += 1
        let id = nextID
        return await withTaskCancellationHandler {
            do {
                let (stream, events) = AsyncThrowingStream<JSONValue, Error>.makeStream(bufferingPolicy: .bufferingOldest(128))
                pending = Pending(id: id, events: events)
                let worker = Task<SenseOutcome, Never> {
                    await runRequestWorker(request, source: source, operation: operation, changed: changed, isEvent: isEvent, eventRoute: eventRoute,
                                           perform: perform, id: id, stream: stream)
                }
                pending?.worker = worker
                let settlement = Task {
                    await settle {
                        let outcome = await worker.value
                        return await self.finish(id, outcome, startingWatch: request == .watch && changed == nil, turn: operation.turn)
                    }
                }
                pending?.settlement = settlement
                if Task.isCancelled { await cancel(id) }
                let outcome = await settlement.value
                _ = await termination?.value
                return outcome
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func runRequestWorker(_ request: SenseRequest, source: any SenseSourceProvider, operation: SenseReadOperation,
                                  changed: SenseMaterial?, isEvent: Bool, eventRoute: SenseNewsBoard.ViewRoute?, perform: SenseActionContext.Perform?, id: Int,
                                  stream: AsyncThrowingStream<JSONValue, Error>) async -> SenseOutcome {
        let wire: JSONValue, attachment: Data?, address: String?
        do {
            (wire, attachment, address) = try await sendRequest(request, source: source, operation: operation, changed: changed,
                                                   isEvent: isEvent, eventRoute: eventRoute, id: id)
        } catch { return .failed(HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record))) }
        do {
            return try await receiveRequest(request, source: source, operation: operation, changed: changed, isEvent: isEvent,
                                            perform: perform, id: id, stream: stream, wire: wire, attachment: attachment, address: address)
        } catch {
            let failure = HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record))
            beginTermination(failure: failure)
            return .failed(failure)
        }
    }

    private func sendRequest(_ request: SenseRequest, source: any SenseSourceProvider, operation: SenseReadOperation,
                             changed: SenseMaterial?, isEvent: Bool, eventRoute: SenseNewsBoard.ViewRoute?, id: Int) async throws -> (JSONValue, Data?, String?) {
        let address: String?
        switch request {
        case .read(let a): address = a
        case .act(_, let a, _): address = a
        case .watch: address = sourceAddress
        case .event: address = if let eventRoute { eventRoute.address } else { sourceFile ?? sourceAddress }
        }
        var wire: JSONValue = .null
        var attachment: Data?
        if !isEvent, !(isFile && request == .watch && changed == nil) {
            let material: SenseMaterial
            if let changed { material = changed }
            else { material = try await source.material(for: record.corner, address: address, operation: operation) }
            try Task.checkCancellation()
            if !isSite || request == .watch {
                sourceAddress = address
            } else if case .read = request { sourceAddress = address }
            if case .file(let path, _, _) = material {
                sourceFile = path
                if sourceAddress == nil { sourceAddress = path }
            }
            if case .pageSnapshot(.object(let fields)) = material,
               case .int(let tab)? = fields["tabId"] { sourceTab = String(tab) }
            (wire, attachment) = try await Self.materialWire(material, dataRoot: dataRoot, source: source, watch: request == .watch)
            if case .read = request, case .fileKind = record.corner, let address,
               !address.hasPrefix("/"), !address.hasPrefix("~"),
               let query = address.split(separator: "?", maxSplits: 1).dropFirst().first,
               let items = URLComponents(string: "?" + String(query))?.queryItems,
               case .object(let fields) = wire,
               items.first(where: { $0.name == "version" })?.value.map(JSONValue.string) != fields["version"] {
                throw SenseFailure(code: "file_changed", message: "The file changed; read from the start.")
            }
        }
        try Task.checkCancellation()
        transport.begin(id: id, seconds: nil)
        if changed != nil {
            try send(.object(["id": .int(Int64(id)), "type": .string("changed"), "material": wire]), attachment: attachment)
        } else {
            var run: [String: JSONValue] = ["id": .int(Int64(id)), "type": .string("run"),
                "sense": try JSONValue.fromEncodable(record),
                "request": Self.requestWire(request), "material": wire]
            run["program"] = try .fromEncodable(OwnedProgram(kind: .sense, id: record.id,
                version: String(record.version), source: script, entry: .sense,
                reach: record.reach))
            try send(.object(run), attachment: attachment)
        }
        return (wire, attachment, address)
    }

    private func receiveRequest(_ request: SenseRequest, source: any SenseSourceProvider, operation: SenseReadOperation,
                                changed: SenseMaterial?, isEvent: Bool, perform: SenseActionContext.Perform?, id: Int,
                                stream: AsyncThrowingStream<JSONValue, Error>, wire: JSONValue, attachment: Data?, address: String?) async throws -> SenseOutcome {
        var progress = SenseEntryProgress()
        let entryAddress = changed != nil || isEvent || request == .watch ? nil : address
        let siteViewEvent = if case .event(_, let revision) = request { isSite && revision != nil } else { false }
        var page: NativePage?
        var acted: JSONValue?
        var actFailure: SenseFailure?
        var lastCallID: Int64 = 0
        var logBytes = 0
        var view: SenseInteractiveView?
        var presented = false
        for try await message in stream {
            try Task.checkCancellation()
            guard case .object(let fields) = message, case .string(let type)? = fields["type"] else {
                throw SenseFailure(code: "bad_output", message: "Sense helper sent an invalid message.")
            }
            if type != "done", type != "entry_failed", type != SenseWire.progress {
                guard case .int(let callID)? = fields["callID"], callID > lastCallID else {
                    throw SenseFailure(code: "bad_output", message: "Sense API requires increasing callIDs.")
                }
                lastCallID = callID
            }
            switch type {
            case SenseWire.progress:
                try recordProgress(fields, progress: &progress, entryAddress: entryAddress, wire: wire, id: id)
                continue
            case SenseWire.log:
                guard case .string(let text)? = fields["text"], logBytes + text.utf8.count <= SenseWire.logBytes else {
                    throw SenseFailure(code: "bad_output", message: "Sense logs exceed 2 KiB or are malformed.")
                }
                logBytes += text.utf8.count
                continue
            case "entry_failed":
                let failure = try JSONDecoder().decode(SenseFailure.self, from: JSONEncoder().encode(fields["failure"] ?? .null))
                try transport.claimCompletion(id)
                return .failed(HelperSenseRunner.failure(failure, provenance: SenseProvenance(record: record)))
            case "done":
                try transport.claimCompletion(id)
                return try await completed(request, page: page, presented: presented, view: view, source: source, isEvent: isEvent,
                                           address: address, wire: wire, changed: changed, acted: acted, actFailure: actFailure)
            default: break
            }
            guard let callback = SenseWire.Callback(rawValue: type) else {
                throw SenseFailure(code: "bad_output", message: "Unknown sense helper message: \(type)")
            }
            switch callback.reply {
            case .source where callback == .sourceCopy:
                guard let attachment else { throw SenseFailure(code: "bad_input", message: "No file snapshot is bound.") }
                try reply(fields, type: callback.reply, value: wire, field: "material", attachment: attachment)
            case .publish:
                guard changed == nil else {
                    try transport.renewProgress(id)
                    try reply(fields, type: callback.reply, value: .null)
                    continue
                }
                let decoded: NativePage
                do {
                    guard case .object(let supplied)? = fields["page"] else {
                        throw SenseFailure(code: "bad_output", message: "Sense publish requires a page.")
                    }
                    decoded = try SenseWire.decodePage(supplied, corner: record.corner)
                    try SenseWire.validatePage(decoded,
                        textError: "Sense page requires an address and at most 40,000 text bytes.")
                } catch {
                    try reject(fields, type: callback.reply, error: error)
                    continue
                }
                page = try boundPage(decoded, material: wire)
                try transport.renewProgress(id)
                try reply(fields, type: callback.reply, value: .null)
            case .present:
                do { view = try SenseWire.view(fields["view"], senseID: record.id, version: record.version) }
                catch { try reject(fields, type: callback.reply, error: error); continue }
                presented = true
                try reply(fields, type: callback.reply, value: .null)
            case .notify:
                try await notify(fields, id: id, type: callback.reply)
            case .source, .state, .app:
                let waitStarted = try transport.suspend(id)
                do {
                    try await service(callback, fields, source: source, operation: operation, address: isEvent ? address : sourceAddress,
                                      siteViewEvent: siteViewEvent, watching: request == .watch)
                    if callback == .sourceRead {
                        let readAddress = if case .string(let a)? = fields["address"] { a } else { entryAddress }
                        if progress.read(address: readAddress) {
                            try transport.renewProgress(id)
                        }
                    }
                }
                catch {
                    var failure = HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record))
                    if isFile, callback == .sourceWatch { failure = fileWatchRefusal(failure) }
                    try reply(fields, type: callback.reply, value: JSONValue.fromEncodable(failure), field: "failure")
                }
                try transport.resume(id, since: waitStarted)
            case .act:
                guard case .string(let verb)? = fields["verb"], case .string(let address)? = fields["address"] else {
                    try reject(fields, type: callback.reply, error: SenseFailure(code: "bad_output",
                        message: "Sense actions are allowed only while answering an act request."))
                    continue
                }
                guard case .act = request, record.verbsEnabled, let perform else {
                    throw SenseFailure(code: "act_denied", message: "Sense actions require an active act request and the app door.")
                }
                let waitStarted = try transport.suspend(id)
                do {
                    acted = try await perform(verb, address, fields["args"] ?? .object([:]))
                    if let acted { pending?.returnedActions.append(acted) }
                    try Task.checkCancellation()
                    try jsonReply(fields, type: callback.reply, value: acted ?? .null)
                } catch {
                    let failure = HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record))
                    actFailure = failure
                    try reply(fields, type: callback.reply, value: JSONValue.fromEncodable(failure), field: "failure")
                }
                try transport.resume(id, since: waitStarted)
            }
        }
        throw CancellationError()
    }

    private func completed(_ request: SenseRequest, page: NativePage?, presented: Bool, view: SenseInteractiveView?,
                           source: any SenseSourceProvider, isEvent: Bool, address: String?, wire: JSONValue,
                           changed: SenseMaterial?, acted: JSONValue?, actFailure: SenseFailure?) async throws -> SenseOutcome {
        if case .read = request, page == nil {
            throw SenseFailure(code: "bad_output", message: "Sense read finished without a page.")
        }
        do {
            if presented, record.status == .on, let registry = SensesHub.shared.registry,
               let current = try await registry.sense(for: record.corner), current.status == .on,
               current.id == record.id, current.version == record.version,
               try registry.helperSelection(current) == selection {
                try Task.checkCancellation()
                var siteSource = isSite ? source as? DoorSource : nil
                var place = isEvent ? address : sourceFile ?? sourceAddress
                if isSite, let tab = wire.objectValue?["snapshot"]?.objectValue?["tabId"]?.strictInt64 {
                    var input: [String: JSONValue] = [:]
                    if let place, place.hasPrefix("{"), case .object(let retained)? = try? JSONValue.parse(Data(place.utf8)) {
                        input = retained
                    }
                    input["tab_id"] = .int(tab)
                    place = try JSONValue.object(input).serialize(pretty: false)
                    siteSource = nil
                }
                await SenseNewsBoard.shared.present(view,
                    route: .init(selection: selection, slot: slot, address: place, siteSource: siteSource))
            }
        } catch { return .failed(HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record))) }
        if case .read = request {
            guard let page else { throw SenseFailure(code: "bad_output", message: "Sense read finished without a page.") }
            return .page(page, SenseProvenance(record: record))
        } else {
            if changed == nil, case .act = request {
                if let actFailure { return .failed(actFailure) }
                guard let acted else {
                    return .failed(SenseFailure(code: "no_action", message: "The sense performed no door action; no success receipt exists."))
                }
                return .acted(acted, SenseProvenance(record: record))
            }
            return .acted(.null, SenseProvenance(record: record))
        }
    }

    private func cancel(_ id: Int) async {
        guard pending?.id == id else { return }
        await terminate(failure: nil, interruption: SenseFailure(code: "cancelled", message: "Sense request cancelled."))
    }

    private func finish(_ id: Int, _ outcome: SenseOutcome, startingWatch: Bool, turn: Turn?) -> SenseOutcome {
        guard let current = pending, current.id == id else { return outcome }
        pending = nil
        var outcome = current.interruption.map(SenseOutcome.failed) ?? outcome
        if startingWatch, case .acted = outcome {
            if isFile, let failure = fileObservationFailure {
                outcome = .failed(fileWatchRefusal(failure))
            } else if requiresWatchSubscription, observation == nil {
                outcome = .failed(SenseFailure(code: "source_unavailable", message: "The sense's watch entry finished without a live subscription."))
            } else if isFile, fileObservationEvents?.isArmed != true {
                let detail = fileObservationEvents?.armingFailure?.localizedDescription ?? "The file observation ended during startup."
                outcome = .failed(fileWatchRefusal(.init(code: "source_unavailable", message: detail)))
            } else {
                watchSettled = !isSite || observation != nil
            }
        }
        if case .failed = outcome, startingWatch || (!watchSettled && observation != nil) { beginTermination(failure: nil) }
        if !current.returnedActions.isEmpty {
            var fields: [String: JSONValue]
            switch outcome {
            case .failed(let failure):
                fields = failure.failureEvidence()
                fields["effects"] = .string("unknown")
            case .acted(let result, _):
                fields = if case .object(let value) = result { value } else { ["result": result] }
            case .page: fields = ["status": .string("ok"), "read": .bool(true)]
            }
            var effects = current.returnedActions.map { action -> ToolFailureError.Effects in
                guard case .object(let value) = action else { return .unknown }
                return OwnedProgramRunner.effects(value) ?? .unknown
            }
            if let reported = OwnedProgramRunner.reportedEffect(fields["effects"]) { effects.append(reported) }
            let merged = ToolFailureError.Effects.merge(effects) ?? .none
            fields["effects"] = .string(merged.rawValue)
            fields["returned_actions"] = .array(current.returnedActions)
            outcome = .acted(.object(fields), SenseProvenance(record: record))
        }
        let receipt: JSONValue
        switch outcome {
        case .failed(let failure): receipt = .object(failure.failureEvidence())
        case .acted(let result, _): receipt = result == .null ? .object(["status": .string("ok")]) : result
        case .page: receipt = .object(["status": .string("ok"), "read": .bool(true)])
        }
        do {
            let uses = try AbilityStore(dataRoot: dataRoot).recordRun(id: record.id, version: record.candidateDigest ?? String(record.version),
                receipt: receipt, nativeSense: record.status == .on && record.origin == .builtIn ? JSONValue.fromEncodable(record) : nil, turn: turn)
            if case .page(let page, var provenance) = outcome {
                provenance.counted(uses)
                outcome = .page(page, provenance)
            }
        } catch {
            switch outcome {
            case .acted(let result, let provenance):
                var fields: [String: JSONValue] = if case .object(let fields) = receipt { fields } else { ["result": result] }
                fields["accounting_error"] = .string(error.localizedDescription)
                outcome = .acted(.object(fields), provenance)
            case .failed(var failure):
                failure.message += " Accounting failed: " + error.localizedDescription
                outcome = .failed(failure)
            case .page(let page, var provenance):
                provenance.counted(nil)
                outcome = .page(page, provenance)
            }
        }
        current.events.finish(); transport.end(id)
        pendingDone.resume()
        pendingDone = ScopedWaiter()
        Task { await onSettled() }
        if isFollowing(), pendingChange != nil {
            onSourceChange()
        }
        return outcome
    }

    @discardableResult
    func stop() async -> SenseFailure? {
        let readerTask = reader
        let observationTask = observation
        let failure = await beginTermination(failure: nil).value
        await readerTask?.value
        await observationTask?.value
        return failure
    }

    func isFollowing() -> Bool { !stopped && watchSettled && observation != nil }

    func stopIfIdle() async -> Bool {
        guard pending == nil, idleHolds == 0, observation == nil else { return false }
        await terminate(failure: nil)
        return true
    }

    func terminate(failure: SenseFailure?, interruption: SenseFailure? = nil) async {
        _ = await beginTermination(failure: failure, interruption: interruption).value
    }

    @discardableResult
    private func beginTermination(failure: SenseFailure?, interruption: SenseFailure? = nil) -> Task<SenseFailure?, Never> {
        if let termination { return termination }
        stopped = true
        let settlement = pending?.settlement
        if var current = pending {
            let reason = interruption ?? failure ?? SenseFailure(code: "cancelled", message: "Sense helper stopped before answering.")
            current.interruption = reason
            current.worker?.cancel()
            current.events.finish(throwing: reason)
            pending = current
        }
        reader?.cancel(); observation?.cancel()
        fileObservationEvents = nil
        pendingDone.resume()
        pendingDone = ScopedWaiter()
        transport.stop()
        let termination = Task { [onExit] in
            await settle {
                if let settlement { _ = await settlement.value }
                await onExit(failure)
            }
            return failure
        }
        self.termination = termination
        return termination
    }

    private func startReader() {
        reader = Task {
            var replied = false
            for await event in transport.events {
                guard !stopped else { return }
                switch event {
                case .frame(let frame):
                    do {
                        guard case .object(var fields) = try JSONValue.parse(frame.header) else {
                            throw SenseFailure(code: "bad_output", message: "Sense helper sent a non-object message.")
                        }
                        let needsPayload = fields["type"]?.stringValue.flatMap(SenseWire.Callback.init(rawValue:))?.needsPayload == true
                        guard frame.flags == (needsPayload ? 2 : 0) else {
                            throw SenseFailure(code: "bad_frame", message: "Unexpected sense attachment.")
                        }
                        if needsPayload {
                            guard fields["id"] != nil, fields["callID"] != nil, frame.payload.count <= SenseWire.callbackBytes,
                                  case .object(let body) = try JSONValue.parse(frame.payload),
                                  Set(fields.keys).isDisjoint(with: body.keys) else {
                                throw SenseFailure(code: "bad_frame", message: "Invalid sense call payload.")
                            }
                            fields.merge(body) { header, _ in header }
                        }
                        replied = true
                        if let current = pending, fields["id"] == .int(Int64(current.id)) {
                            if fields["type"] == .string("failed") {
                                throw try JSONDecoder().decode(SenseFailure.self, from: JSONEncoder().encode(fields["failure"] ?? .null))
                            }
                            if case .dropped = current.events.yield(.object(fields)) {
                                throw SenseFailure(code: "output_limit", message: "Sense helper exceeded its pending message limit.")
                            }
                        } else {
                            throw SenseFailure(code: "bad_output", message: "Sense helper sent a message outside its request.")
                        }
                    } catch {
                        let failure = HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record))
                        await terminate(failure: failure); return
                    }
                case .ended(let detail):
                    let failure = SenseFailure(code: replied ? "crashed" : "spawn_failed", message: detail)
                    await terminate(failure: failure); return
                }
            }
            if !stopped {
                let failure = transport.failure ?? SenseFailure(code: "resource_limit", message: "Sense helper output ended before its process settled.")
                await terminate(failure: failure)
            }
        }
    }

    func postNews(_ news: SenseNews, fromEntry: Bool = false) async throws {
        guard let registry = SensesHub.shared.registry else {
            throw SenseFailure(code: "source_unavailable", message: "Sense news registry is not installed.")
        }
        guard record.status == .on,
              let current = try await registry.sense(for: record.corner), current.status == .on,
              current.id == record.id, current.version == record.version else { return }
        var news = news
        news.observationID = isSite ? sourceTab : sourceFile
        news.watch = observationGeneration.uuidString
        guard await SenseNewsBoard.shared.post(news) else {
            try Task.checkCancellation()
            if fromEntry { throw SenseFailure(code: "news_not_kept", message: "Sense news was not accepted by private news storage.") }
            return
        }
    }

    func send(_ message: JSONValue, attachment: Data? = nil) throws {
        guard !stopped else { throw SenseFailure(code: "crashed", message: "Sense helper has stopped.") }
        try transport.send(message, flags: attachment == nil ? 0 : 1, payload: attachment ?? Data())
    }

    private static func requestWire(_ request: SenseRequest) -> JSONValue {
        switch request {
        case .read(let address): .object(["type": .string("read"), "address": address.map(JSONValue.string) ?? .null])
        case .act(let verb, let address, let args): .object(["type": .string("act"), "verb": .string(verb), "address": .string(address), "args": args])
        case .watch: .object(["type": .string("watch")])
        case .event(let event, _): .object(["type": .string("event"), "event": event])
        }
    }
}
