import Foundation
import PersistenceCore
import NativeAgentCore
// Blueprint: | `SenseHelperProcess+Callbacks.swift` | Service admitted sense callbacks and frame their replies |

extension SenseHelperProcess {
    func recordProgress(_ fields: [String: JSONValue], progress: inout SenseEntryProgress, entryAddress: String?, wire: JSONValue, id: Int) throws {
        let accepted: Bool
        if let readAddress = fields["readAddress"] {
            let expected = entryAddress.map(JSONValue.string) ?? .null
            guard wire != .null,
                  readAddress == expected, fields["n"] == nil else {
                throw SenseFailure(code: "bad_output", message: "Sense progress must identify its supplied source read.")
            }
            accepted = progress.read(address: entryAddress)
        } else {
            let value: Double
            switch fields["n"] {
            case .int(let n): value = Double(n)
            case .double(let n): value = n
            default: throw SenseFailure(code: "bad_output", message: "Sense progress requires a finite number.")
            }
            accepted = try progress.advance(to: value) != nil
        }
        if accepted { try transport.renewProgress(id) }
    }

    func notify(_ fields: [String: JSONValue], id: Int, type: SenseWire.Reply) async throws {
        var news: SenseNews
        do {
            news = try SenseWire.news(fields["news"], senseID: record.id, version: record.version,
                error: "Sense news requires address and summary (at most 4,000 bytes).")
            news.address = ContextSecretContentPolicy.redactedFragment(news.address)
            news.summary = ContextSecretContentPolicy.redactedFragment(news.summary)
        } catch { try reject(fields, type: type, error: error); return }
        guard news.summary.utf8.count <= SenseWire.newsBytes else {
            throw SenseFailure(code: "bad_output", message: "Sense news requires an address and summary.")
        }
        try transport.renewProgress(id)
        do { try await postNews(news, fromEntry: true) }
        catch {
            let failure = HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record))
            try reply(fields, type: type, value: JSONValue.fromEncodable(failure), field: "failure")
            return
        }
        try reply(fields, type: type, value: .null)
    }

    func service(_ callback: SenseWire.Callback, _ fields: [String: JSONValue], source: any SenseSourceProvider, operation: SenseReadOperation,
                 address boundAddress: String?, siteViewEvent: Bool, watching: Bool) async throws {
        switch callback {
        case .appRead:
            guard let apps else { throw SenseFailure(code: "unavailable", message: "App reading is not connected.") }
            let targets = Dictionary((record.reach.apps ?? []).map { ($0, "read") }, uniquingKeysWith: { first, _ in first })
            let value = try await apps(fields["args"] ?? .null, targets, operation)
            try jsonReply(fields, type: callback.reply, value: value)
        case .sourceRead:
            let corner = record.corner
            guard fields["corner"] == .string(corner.key) else {
                throw SenseFailure(code: "source_denied", message: "Sense source must stay in its declared corner.")
            }
            switch fields["address"] {
            case nil, .null, .string: break
            default: throw SenseFailure(code: "bad_output", message: "Sense source address must be a string or null.")
            }
            let address: String? = if !siteViewEvent, case .string(let value)? = fields["address"] { value } else { boundAddress }
            if case .fileKind = record.corner, let address,
               address != boundAddress, address != sourceFile,
               address != sourceFile.map({ URL(fileURLWithPath: $0).absoluteString }) {
                let path = URL(string: address).flatMap { $0.isFileURL ? $0.path : nil } ?? address
                let candidate = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
                guard path.hasPrefix("/"), record.reach.readPaths.contains(where: {
                    let root = URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path
                    return NativeAgentWorkspaceRoot.relativePath(candidate, under: root) != nil
                }) else {
                    throw SenseFailure(code: "source_denied", message: "Sense source must stay at its requested file or declared read reach.")
                }
            }
            let material = try await source.material(for: corner, address: address, operation: operation)
            if watching, address == boundAddress, let requested = (source as? DoorSource)?.fileWatchAddress(dataRoot: dataRoot),
               case .file(let path, _, _) = material, URL(fileURLWithPath: path).standardizedFileURL.path != requested {
                throw SenseFailure(code: "source_denied", message: "The watched path must retain its requested address.")
            }
            let (wire, attachment) = try await Self.materialWire(material, dataRoot: dataRoot, source: source, watch: watching)
            try Task.checkCancellation()
            if let attachment { try reply(fields, type: callback.reply, value: wire, field: "material", attachment: attachment) }
            else { try jsonReply(fields, type: callback.reply, value: wire) }
        case .sourceWatch:
            guard record.mode == .live, fields["corner"] == .string(record.corner.key) else {
                throw SenseFailure(code: "source_denied", message: "Only a live sense may subscribe to its declared corner.")
            }
            if observation == nil {
                guard let provider = source as? any SenseSourceWatchingProvider else {
                    throw SenseFailure(code: "unsupported", message: "Sense source does not provide live change events.")
                }
                let watchAddress = (source as? DoorSource)?.fileWatchAddress(dataRoot: dataRoot) ?? boundAddress
                let changes = try await provider.changes(for: record.corner, address: watchAddress, operation: operation.observing())
                let initialFileChange: SenseSourceChange?
                if isFile {
                    var iterator = changes.makeAsyncIterator()
                    let first = await iterator.next(isolation: self)
                    try Task.checkCancellation()
                    guard let first else {
                        throw fileWatchRefusal(.init(code: "source_unavailable", message: "The file observation ended before its first reading."),
                            path: watchAddress)
                    }
                    switch first {
                    case .unavailable(let failure): throw fileWatchRefusal(failure, path: watchAddress)
                    case .changed(.file(let path, _, _), let reading?, _):
                        sourceFile = path
                        fileObservationEvents = reading.events
                    case .absent(_, let events):
                        sourceFile = watchAddress
                        fileObservationEvents = events
                    case .changed:
                        throw fileWatchRefusal(.init(code: "source_unavailable", message: "The source supplied no checked file reading."),
                            path: watchAddress)
                    }
                    initialFileChange = first
                } else { initialFileChange = nil }
                try Task.checkCancellation()
                guard !stopped else { throw CancellationError() }
                let appObservation: JSONValue?
                if case .app = record.corner {
                    appObservation = Self.appObservation(try await source.material(for: record.corner, address: sourceAddress,
                        operation: operation.observing()))
                } else { appObservation = nil }
                try Task.checkCancellation()
                guard !stopped else { throw CancellationError() }
                if case .app = record.corner { lastAppObservation = appObservation }
                observedSource = source
                let generation = UUID()
                observationGeneration = generation
                observation = Task.detached(priority: .utility) { [weak self] in
                    if let initialFileChange { await self?.receiveChange(initialFileChange, generation: generation, initial: true) }
                    for await change in changes {
                        guard !Task.isCancelled else { break }
                        await self?.receiveChange(change, generation: generation)
                    }
                    await self?.observationEnded(generation)
                }
            }
            try reply(fields, type: callback.reply, value: .bool(true), field: "subscribed")
        default:
            let call = try AbilityStore.NotebookCall(callback, fields: fields)
            _ = try call.checkedWriteValue()
            let value = try AbilityStore.withLock {
                if call.writes, record.status != .draft {
                    let registry = FileSenseRegistry(dataRoot: dataRoot)
                    guard let current = try registry.presentationRecords().first(where: { $0.id == record.id }),
                          current.status == .on, (try? registry.helperSelection(current)) == selection else {
                        throw SenseFailure(code: "state_changed", message: "The notebook's sense was stopped or replaced.")
                    }
                }
                return try AbilityStore.notebook(notebook, call: call)
            }
            try jsonReply(fields, type: callback.reply, value: value)
        }
    }

    func boundPage(_ input: NativePage, material: JSONValue) throws -> NativePage {
        var page = input
        if record.status == .on && !record.verbsEnabled { for i in page.things.indices { page.things[i].verbs = [] } }
        if let more = page.more, case .fileKind = record.corner, case .object(let material) = material,
           case .string(let version)? = material["version"] {
            let parts = more.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            guard var query = URLComponents(string: "?" + (parts.count == 2 ? String(parts[1]) : "")) else {
                throw SenseFailure(code: "bad_output", message: "Sense file continuation has an invalid query.")
            }
            query.queryItems = (query.queryItems ?? []).filter { $0.name != "version" } + [URLQueryItem(name: "version", value: version)]
            page.more = String(parts[0]) + "?" + (query.percentEncodedQuery ?? "")
        }
        return page
    }

    func jsonReply(_ fields: [String: JSONValue], type: SenseWire.Reply, value: JSONValue) throws {
        guard !stopped else { throw SenseFailure(code: "crashed", message: "Sense helper has stopped.") }
        try transport.send(.object(["type": .string(type.rawValue), "id": fields["id"] ?? .null, "callID": fields["callID"] ?? .null]),
            flags: 2, payload: PlugFrame.json(value))
    }

    func reject(_ fields: [String: JSONValue], type: SenseWire.Reply, error: Error) throws {
        try reply(fields, type: type, value: .fromEncodable(SenseFailure(error, code: "bad_output")), field: "failure")
    }

    func reply(_ fields: [String: JSONValue], type: SenseWire.Reply, value: JSONValue, field: String = "value", attachment: Data? = nil) throws {
        var response: [String: JSONValue] = ["type": .string(type.rawValue), "id": fields["id"] ?? .null, field: value]
        if let callID = fields["callID"] { response["callID"] = callID }
        try send(.object(response), attachment: attachment)
    }
}
