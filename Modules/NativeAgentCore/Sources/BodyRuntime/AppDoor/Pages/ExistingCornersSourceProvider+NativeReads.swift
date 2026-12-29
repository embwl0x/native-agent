import Foundation
import MacNerves
import PersistenceCore
import SenseCore
import NativeAgentCore
// Blueprint: | `ExistingCornersSourceProvider+NativeReads.swift` | Gated corner reads and observations |

extension ExistingCornersSourceProvider {
    public init(
        rawRead: @escaping @Sendable (String, [String: JSONValue], Turn?, ExistingCornerReadOperation) async throws -> JSONValue,
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        chrome: (@Sendable () -> ChromeControlRuntime)? = nil
    ) {
        self.init(readMaterial: { corner, address, operation in
            try await ExistingCornersSourceProvider.readCornerMaterial(corner, address: address, operation: operation,
                rawRead: rawRead, dataRoot: dataRoot, chrome: chrome)
        }, readPage: { corner, address, operation in
            try await ExistingCornersSourceProvider.readCornerPage(corner, address: address, operation: operation,
                rawRead: rawRead, dataRoot: dataRoot)
        }, readChanges: { corner, address, operation in
            try await ExistingCornersSourceProvider.observeCorner(corner, address: address, operation: operation,
                rawRead: rawRead, dataRoot: dataRoot, chrome: chrome)
        }, reportWatches: { await NativeChromeNews.shared.liveWatches() })
    }

    private typealias RawCornerRead = @Sendable (String, [String: JSONValue], Turn?, ExistingCornerReadOperation) async throws -> JSONValue

    static func requireDocumentFileMaterial(_ reply: JSONValue) throws {
        let fields = reply.objectValue
        let result = ToolResult(reply)
        let unsupported = JSONValue.string(MacDocumentRead.ExtractionFailure.unsupportedType.rawValue)
        if fields?["path"]?.nonemptyString != nil {
            if fields?["ok"] == .bool(true), fields?["source"] == .string("file"), case .string? = fields?["text"], result.hasReadEvidence() { return }
            if fields?["ok"] == .bool(false), fields?["read"] == .bool(false),
               fields?["status"] == unsupported, fields?["error"] == unsupported { return }
        }
        let reason = fields?["reason"]?.nonemptyString ?? fields?["detail"]?.nonemptyString
            ?? fields?["message"]?.nonemptyString ?? result.failure
        throw SenseFailure(code: "source_unavailable",
            message: reason ?? "The document reader did not return evidence for a caller-named file.", remedy: result.remedy)
    }

    private static func readCornerMaterial(_ corner: SenseCorner, address: String?, operation: SenseReadOperation,
                                           rawRead: RawCornerRead, dataRoot: URL,
                                           chrome: (@Sendable () -> ChromeControlRuntime)?) async throws -> SenseMaterial {
        let turn = operation.turn
        let passiveObservation = operation.passive
        let (tool, input) = try ExistingCornersReaders.route(corner, address, turn: turn)
        let readerInput = input.filter { !$0.key.hasPrefix("__sense_") }
        if case .fileKind = corner, input["__sense_reader"] == .string("read") {
            let preflight = try await rawRead("read", input.filter { !$0.key.hasPrefix("__") }, turn, .init(sense: operation))
            try requireDocumentFileMaterial(preflight)
        }
        switch corner {
        case .app:
            var appInput = readerInput
            appInput["__sense_app_material"] = .bool(true)
            appInput["__sense_app_observation"] = passiveObservation
                ? .bool(true) : input["__sense_app_observation"]
            let result = try await rawRead(tool, appInput, turn, .init(sense: operation, passiveObservation: passiveObservation))
            try ExistingCornersReaders.requireReadable(result)
            return .accessibility(result)
        case .fileKind:
            guard let path = input["path"]?.nonemptyString else {
                throw SenseFailure(code: "source_unavailable", message: "A file sense needs a path.")
            }
            if input["document"] == .bool(true) {
                try SenseSandboxProfile.requirePublicPath(path, dataRoot: dataRoot,
                    personaRoot: PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot))
                let result = try await rawRead("read", readerInput, turn, .init(sense: operation))
                return .text(try ExistingCornersReaders.documentText(result))
            }
            let result = try await rawRead("read_file", readerInput, turn, .init(sense: operation, metadataOnly: true))
            if case .object(let object) = result, object["ok"] == .bool(false),
               object["error_code"] == .string("file_not_found"), object["path_kind"] == .string("missing"),
               case .string(let resolved)? = object["path"] {
                guard URL(fileURLWithPath: resolved).standardizedFileURL.path
                    == URL(fileURLWithPath: NativeAgentWorkspaceRoot.fileSpelling(path)).standardizedFileURL.path else {
                    throw SenseFailure(code: "source_unavailable", message: "File observation must retain its requested path.")
                }
                try SenseSandboxProfile.requirePublicPath(resolved, dataRoot: dataRoot,
                    personaRoot: PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot))
                throw SenseFailure(code: "source_absent", message: "Watched path is absent: \(resolved)")
            }
            guard case .object(let object) = result, object["ok"] == .bool(true),
                  case .string(let resolved)? = object["path"], case .int(let bytes)? = object["bytes"],
                  let count = Int(exactly: bytes), count >= 0 else {
                throw SenseFailure(code: "source_unavailable", message: try ExistingCornersReaders.outputText(result))
            }
            try SenseSandboxProfile.requirePublicPath(resolved, dataRoot: dataRoot,
                personaRoot: PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot))
            return .file(path: resolved, bytes: count)
        case .site(let host):
            if tool == "read_page" {
                let fetched = try await rawRead(tool, readerInput, turn, .init(sense: operation))
                try ExistingCornersReaders.requireReadable(fetched)
                guard case .object(let fields) = fetched, let requestedURL = fields["url"]?.nonemptyString else {
                    throw SenseFailure(code: "source_unavailable", message: "The web reader did not return its fetched document.")
                }
                let observedURL: String
                if fields["text_reader"] == .string("browser") {
                    guard fields["page"] != nil, fields["receipt"]?.objectValue?["action"] == .string("navigate") else {
                        throw SenseFailure(code: "source_unavailable", message: "The rendered web reader supplied no page and navigation receipt.")
                    }
                    observedURL = requestedURL
                } else {
                    guard case .object(let coverage)? = fields["coverage"] else {
                        throw SenseFailure(code: "source_unavailable", message: "The HTTP reader supplied no extraction coverage.")
                    }
                    observedURL = coverage["final_url"]?.nonemptyString ?? requestedURL
                }
                guard host == "*" || URL(string: observedURL)?.host?.lowercased() == host.lowercased() else {
                    throw SenseFailure(code: "source_unavailable", message: "The fetched document does not match \(corner.key).")
                }
                return .pageSnapshot(fetched)
            }
            var snapshotInput = readerInput
            guard let chrome else { throw SenseFailure(code: "source_unavailable", message: "The Chrome source is not installed.") }
            let address: [String: JSONValue]
            do {
                address = try await chrome().existingPageAddress(host: host,
                    tabID: snapshotInput["tab_id"]?.strictInt64, context: .init(dataRoot: dataRoot, deadline: operation.deadline,
                        observationMode: operation.passive ? .passive : .interactive))
            } catch let error as ChromeControlRuntimeError {
                throw SenseFailure(code: "source_unavailable", message: error.localizedDescription, remedy: error.remedy)
            }
            snapshotInput.merge(address) { supplied, _ in supplied }
            let readInput = snapshotInput
            let snapshot = try await rawRead(tool, readInput, turn, .init(sense: operation, lookSource: "app"))
            guard case .object(let page) = snapshot,
                  page["snapshotId"]?.nonemptyString != nil,
                  case .array? = page["nodes"] else {
                throw SenseFailure(code: "source_unavailable", message: try ExistingCornersReaders.outputText(snapshot))
            }
            if host != "*", URL(string: page["url"]?.nonemptyString ?? "")?.host?.lowercased() != host.lowercased() {
                throw SenseFailure(code: "source_unavailable", message: "The Chrome snapshot does not match \(corner.key).")
            }
            return .pageSnapshot(snapshot)
        case .stream(let id) where id == "mac.read":
            return .text(try ExistingCornersReaders.documentText(await rawRead(tool, readerInput, turn, .init(sense: operation))))
        case .stream:
            return .text(try ExistingCornersReaders.outputText(await rawRead(tool, readerInput, turn, .init(sense: operation))))
        case .need:
            throw SenseFailure(code: "unsupported", message: "There is no existing reader for \(corner.key).")
        }
    }

    private static func readCornerPage(_ corner: SenseCorner, address: String?, operation: SenseReadOperation,
                                       rawRead: RawCornerRead, dataRoot: URL) async throws -> NativePage {
        let turn = operation.turn
        let (tool, input) = try ExistingCornersReaders.route(corner, address, turn: turn)
        let result = try await rawRead(tool, input.filter { !$0.key.hasPrefix("__sense_") }, turn, .init(sense: operation))
        if case .app = corner, let page = try SenseScreenThings.page(in: result) {
            return try SenseNativePages.window(page, arguments: input)
        }
        let text = try ExistingCornersReaders.outputText(result)
        let resolvedAddress = address ?? corner.key
        var things: [NativeThing] = []
        if case .site = corner,
           let page = ChromePageMirror.page(tab: input["tab_id"]?.strictInt64
                ?? (result.objectValue?["tabId"] ?? result.objectValue?["tab_id"])?.strictInt64,
                dataRoot: dataRoot, session: turn?.verifiedSessionID), text.hasPrefix(page.text) {
            things = page.rows.map {
                NativeThing(name: $0.label, kind: $0.role, address: page.url + "#" + $0.node)
            }
        }
        if case .object(let object) = result {
            if case .object(let detail)? = object["detail"],
               case .object(let controls)? = detail["controls"],
               case .array(let rows)? = controls["affordances"] {
                things = rows.compactMap { row in
                    guard case .object(let fields) = row,
                          let name = (fields["name"] ?? fields["label"])?.nonemptyString,
                          let handle = fields["handle"]?.nonemptyString else { return nil }
                    return NativeThing(name: name, kind: fields["role"]?.nonemptyString ?? "control",
                        address: resolvedAddress + "#" + handle)
                }
            }
        }
        if case .app = corner { things = try SenseScreenThings.things(in: result, corner: corner) }
        if things.isEmpty {
            things = [NativeThing(name: resolvedAddress, kind: "source", address: resolvedAddress)]
        }
        var more: String?
        if case .object(let object) = result, case .object(let next)? = object["next"] {
            more = try JSONValue.object(next).serialize(pretty: false)
        }
        var windowInput = input
        var pageCorner = corner
        if case .fileKind(let kind) = corner {
            if case .object(let fields) = result, windowInput["version"] == nil, let version = fields["version"] {
                windowInput["version"] = version
            }
            if kind == "*", let path = input["path"]?.nonemptyString {
                pageCorner = .fileKind(URL(fileURLWithPath: path).pathExtension.lowercased())
            }
        }
        if case .app("*") = corner, let app = input["app"]?.nonemptyString,
           case .matched(let target) = MacBackgroundSight.resolve(app, among: defaultMacAXElementSource().runningApps()),
           let bundle = target.bundleIdentifier { pageCorner = .app(bundleID: bundle) }
        if case .site("*") = corner, case .object(let fields) = result,
           let url = fields["url"]?.nonemptyString, let host = URL(string: url)?.host {
            pageCorner = .site(host: host.lowercased())
        }
        return try SenseNativePages.window(NativePage(corner: pageCorner, address: resolvedAddress,
            title: pageCorner.key, text: text, things: things, more: more), arguments: windowInput)
    }

    private static func observeCorner(_ corner: SenseCorner, address: String?, operation: SenseReadOperation,
                                      rawRead: @escaping RawCornerRead, dataRoot: URL,
                                      chrome: (@Sendable () -> ChromeControlRuntime)?) async throws -> AsyncStream<SenseSourceChange> {
        let operation = operation.observing()
        let turn = operation.turn
        let context = MacOperationContext(dataRoot: dataRoot, observationMode: .passive)
        if case .site(let host) = corner {
            let (_, input) = try ExistingCornersReaders.route(corner, address, turn: turn)
            guard input["__sense_action"] != .string("web.read") else {
                throw SenseFailure(code: "unsupported", message: "A fetched web document has no event-backed live source; no Chrome page was substituted.")
            }
            guard let chrome else {
                throw SenseFailure(code: "source_unavailable", message: "The Chrome change source is not installed.")
            }
            let tab: Int64
            let watch = UUID(), runtime = chrome()
            let changes: AsyncThrowingStream<JSONValue, Error>
            do {
                let address = try await chrome().existingPageAddress(host: host, tabID: input["tab_id"]?.strictInt64, context: context)
                guard case .int(let resolvedTab)? = address["tab_id"] else {
                    throw SenseFailure(code: "source_unavailable", message: "The site has no existing Chrome tab.")
                }
                tab = resolvedTab
                changes = try await runtime.pageChanges(host: host, tabID: tab, context: context, id: watch)
            } catch let error as ChromeControlRuntimeError {
                throw SenseFailure(code: "source_unavailable", message: error.localizedDescription, remedy: error.remedy)
            }
            let pair = AsyncStream<SenseSourceChange>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let task = Task.detached(priority: .utility) {
                defer { pair.continuation.finish() }
                do {
                    for try await snapshot in changes {
                        guard !Task.isCancelled else { return }
                        if case .object(let fields) = snapshot, case .string(let reason)? = fields["__sense_change_failure"] {
                            await reportChromeObservationFailure(reason, chrome: chrome, tab: tab)
                            continue
                        }
                        await runtime.pages.awaitReceipt(id: watch)
                        guard !Task.isCancelled else { return }
                        if let fields = snapshot.objectValue, NativeChromeNews.consequence(fields, id: watch, chrome: runtime) { continue }
                        pair.continuation.yield(.changed(.pageSnapshot(snapshot)))
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    await reportChromeObservationFailure(error.localizedDescription, chrome: chrome, tab: tab)
                }
            }
            pair.continuation.onTermination = { _ in task.cancel() }
            return pair.stream
        }
        guard case .app(let bundleID) = corner, bundleID != "*" else {
            throw SenseFailure(code: "source_unavailable", message: "App observation needs a concrete already-running app.")
        }
        let provider = ExistingCornersSourceProvider(rawRead: rawRead, dataRoot: dataRoot, chrome: chrome)
        let (_, route) = try ExistingCornersReaders.route(corner, address, turn: turn)
        let observationAddress = try JSONValue.object(route.merging(["__sense_app_observation": .bool(true)]) { _, new in new }).serialize(pretty: false)
        _ = try await provider.material(for: corner, address: observationAddress, operation: operation)
        let events = try MacAppSourceEvents(bundleID: bundleID, context: context)
        let pair = AsyncStream<SenseSourceChange>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let task = Task.detached(priority: .utility) {
            defer { events.cancel(); pair.continuation.finish() }
            do {
                for try await _ in events.stream {
                    try Task.checkCancellation()
                    let material = try await provider.material(for: corner, address: observationAddress, operation: operation)
                    guard case .accessibility(.object(var fields)) = material else {
                        throw SenseFailure(code: "source_unavailable", message: "The app reader returned no accessibility object.")
                    }
                    fields["ax_watch_coverage"] = events.coverage
                    pair.continuation.yield(.changed(.accessibility(.object(fields))))
                }
            } catch {
                guard !Task.isCancelled else { return }
                await ExistingCornersSourceProvider.postWatchFailure(error, corner: corner,
                    address: address ?? corner.key, observationID: nil, what: "App")
            }
        }
        pair.continuation.onTermination = { _ in task.cancel(); events.cancel() }
        return pair.stream
    }

    private static func reportChromeObservationFailure(_ reason: String, chrome: @Sendable () -> ChromeControlRuntime,
                                                        tab: Int64) async {
        await chrome().recordCaptureError(reason, tabID: tab)
    }
}
