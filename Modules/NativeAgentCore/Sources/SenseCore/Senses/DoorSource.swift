import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `DoorSource.swift` | Binds admitted material and file identity to a sense request and checks source freshness |

actor DoorSource: SenseNativePageSource, SenseSourceWatchingProvider, SenseFileReadReporting {
    let corner: SenseCorner
    let input: [String: JSONValue]
    let address: String?
    let scope: String
    let raw: @Sendable (SenseReadOperation) async throws -> JSONValue
    let convert: @Sendable (JSONValue, SenseReadOperation) async throws -> SenseMaterial
    var result: Task<JSONValue, Error>?
    var captured: SenseMaterial?
    var fileRead: [String: JSONValue]?
    var completePage: NativePage?

    init(corner: SenseCorner, input: [String: JSONValue], address: String?, scope: String,
         raw: @escaping @Sendable (SenseReadOperation) async throws -> JSONValue,
         material: @escaping @Sendable (JSONValue, SenseReadOperation) async throws -> SenseMaterial) {
        self.corner = corner; self.input = input; self.address = address; self.scope = scope; self.raw = raw; convert = material
    }

    deinit { result?.cancel() }

    nonisolated func fresh() -> DoorSource { DoorSource(corner: corner, input: input, address: address, scope: scope, raw: raw, material: convert) }

    func didReadFile(path: String, bytes: Int, version: String, data: Data) {
        guard fileRead == nil else { return }
        captured = .file(path: path, bytes: bytes, data: data)
        fileRead = ["ok": .bool(true), "status": .string("ok"), "path": .string(path),
            "bytes": .int(Int64(bytes)), "version": .string(version), "offset": .int(0), "returned_bytes": .int(Int64(bytes))]
    }

    func fileEnvelope() -> [String: JSONValue]? { fileRead }

    func changes(for corner: SenseCorner, address: String?, operation: SenseReadOperation) async throws -> AsyncStream<SenseSourceChange> {
        guard input["__sense_action"] != .string("web.read") else {
            throw SenseFailure(code: "unsupported", message: "A fetched web document has no event-backed live source; no Chrome page was substituted.")
        }
        guard ![.string("browser.text"), .string("browser.links")].contains(input["__sense_action"] ?? .null) else {
            throw SenseFailure(code: "unsupported", message: "A visible browser read has no passive event source; no Chrome page was substituted.")
        }
        guard corner == self.corner, let source = SensesHub.shared.source as? any SenseSourceWatchingProvider else {
            throw SenseFailure(code: "unsupported", message: "This corner has no event-backed source watch.")
        }
        if case .file(let path, _, _)? = captured {
            guard case .object(var arguments) = try JSONValue.parse(Data(readAddress().utf8)) else {
                throw SenseFailure(code: "source_unavailable", message: "A file watch requires its admitted read address.")
            }
            arguments["path"] = .string(path)
            return try await source.changes(for: corner, address: JSONValue.object(arguments).serialize(pretty: false), operation: operation)
        }
        return try await source.changes(for: corner, address: readAddress(), operation: operation)
    }

    nonisolated func readAddress() throws -> String {
        var arguments = input.filter { (!$0.key.hasPrefix("__")
            || ["__sense_reader", "__sense_action"].contains($0.key)) && !["raw", "wrong", "why"].contains($0.key)
        }
        if case .fileKind = corner, arguments["path"] == nil, let address { arguments["path"] = .string(address) }
        if case .app(let id) = corner, arguments["app"] == nil { arguments["app"] = .string(id) }
        if case .stream(id: "web") = corner, arguments["url"] == nil, let address { arguments["url"] = .string(address) }
        return try JSONValue.object(arguments).serialize(pretty: false)
    }

    func page(for corner: SenseCorner, address: String?, operation: SenseReadOperation) async throws -> NativePage {
        let result = try await rawResult(operation: operation)
        let text = if case .site = corner, case .object(let fields) = result, case .string(let content)? = fields["text"] { content }
            else if let content = SenseScreenThings.text(in: result) { content }
            else if case .string(let text) = result { text } else { try result.serialize(pretty: false) }
        var more: String?
        if case .object(let fields) = result, let next = fields["next"] { more = try next.serialize(pretty: false) }
        var arguments = input
        if case .string(let requested)? = input["__sense_address"], requested.hasPrefix("{"),
           case .object(let fields) = try JSONValue.parse(Data(requested.utf8)) {
            arguments.merge(fields) { _, new in new }
        }
        if case .fileKind = self.corner, case .object(let fields) = result,
           arguments["version"] == nil, let version = fields["version"] { arguments["version"] = version }
        if arguments["path"] == nil, case .fileKind = self.corner, let address { arguments["path"] = .string(address) }
        if case .app = self.corner, var entire = try SenseScreenThings.page(in: result) {
            entire.corner = self.corner
            completePage = entire
            return try SenseNativePages.window(entire, arguments: arguments)
        }
        let things: [NativeThing]
        var pageAddress = try (address ?? readAddress())
        let chromeRead = !["web.read", "browser.text", "browser.links"].contains({
            if case .string(let action)? = input["__sense_action"] { action } else { "" }
        }())
        if case .site = corner, chromeRead, case .pageSnapshot(let snapshot) = try await material(for: corner, address: address, operation: operation) {
            things = try SenseNativePages.chromeThings(snapshot)
            if case .object(let fields) = snapshot, case .string(let url)? = fields["url"], let host = URL(string: url)?.host {
                pageAddress = SenseNativePages.chromeAddress(host: host, url: url)
            }
            if case .object(let fields) = result, case .object(let next)? = fields["next"], case .string(let place)? = next["more"] {
                more = place
            }
        } else { things = try SenseScreenThings.things(in: result, corner: self.corner) }
        let title = if case .site = corner, input["__sense_action"] == .string("web.read"),
                       let fetchedTitle = result.objectValue?["title"]?.stringValue { fetchedTitle } else { self.corner.key }
        let entire = NativePage(corner: self.corner, address: pageAddress,
            title: title, text: text, things: things, more: more)
        completePage = entire
        if case .site = corner { return entire }
        return try SenseNativePages.window(entire, arguments: arguments)
    }

    func fullPage(operation: SenseReadOperation) async throws -> NativePage {
        if let completePage { return completePage }
        _ = try await page(for: corner, address: address, operation: operation)
        guard let completePage else { throw SenseFailure(code: "source_unavailable", message: "The native screen snapshot is unavailable.") }
        return completePage
    }

    /// The admitted read owns its shared raw flight through exit; cancellation prevents late material publication.
    func rawResult(operation: SenseReadOperation) async throws -> JSONValue {
        try Task.checkCancellation()
        let task: Task<JSONValue, Error>
        if let result { task = result }
        else {
            task = Task { try await readRaw(operation: operation) }
            result = task
        }
        let value = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        return value
    }

    @concurrent nonisolated private func readRaw(operation: SenseReadOperation) async throws -> JSONValue {
        var operation = operation
        operation.options.raw = true; operation.perform = nil
        return try await raw(operation)
    }

    func material(for corner: SenseCorner, address: String?, operation: SenseReadOperation) async throws -> SenseMaterial {
        guard corner == self.corner else { throw SenseFailure(code: "source_unavailable", message: "That corner is outside this read.") }
        // Sense addresses select only things in this call's authorized material, never another file, app or tab.
        if case .fileKind = corner, let address {
            let path = try Self.requestedFilePath(address)
            let capturedPath: String? = if case .file(let file, _, _)? = captured { file } else { nil }
            let admittedPaths = [self.address, input["path"]?.stringValue].compactMap { $0 }
            func matches(_ path: String) -> Bool {
                guard let identity = Self.absoluteFileIdentity(path) else { return admittedPaths.contains(path) }
                if let capturedPath { return identity == capturedPath }
                return admittedPaths.contains { Self.absoluteFileIdentity($0) == identity }
            }
            // Any address a view served in this scope published (a cursor, a page, a thing) names a position within its own file.
            guard path.map(matches) == true || (input["__sense_address"] == .string(address)
                && SenseDoorViews.shared.latest.contains { view in
                    guard view.scope == scope, view.page.corner == corner,
                          view.page.address == address || view.page.more == address || view.page.things.contains(where: { $0.address == address }) else { return false }
                    if case .file(let servedPath, _, _)? = view.capturedMaterial, let capturedPath { return servedPath == capturedPath }
                    return view.materialRef.map(matches) == true
                }) else {
                throw SenseFailure(code: "source_denied", message: "This read provides material only for its admitted file.")
            }
        }
        if let captured { return captured }
        let material: SenseMaterial
        if input["raw"] == .bool(true) {
            material = try await convert(rawResult(operation: operation), operation)
        } else if case .fileKind = corner {
            guard let provider = SensesHub.shared.source else {
                throw SenseFailure(code: "source_unavailable", message: "The admitted file source is unavailable.")
            }
            material = try await provider.material(for: corner, address: readAddress(), operation: operation)
        } else { material = try await convert(rawResult(operation: operation), operation) }
        if case .app(let bundle) = corner, case .accessibility(let tree) = material {
            try Task.checkCancellation()
            operation.appCapture?.record(bundleID: bundle, tree: tree)
        }
        try Task.checkCancellation()
        captured = material
        return material
    }

    private static func requestedFilePath(_ address: String) throws -> String? {
        if address.hasPrefix("{") {
            return try JSONValue.parse(Data(address.utf8)).objectValue?["path"]?.stringValue
        }
        if address.hasPrefix("file:"), let base = address.split(separator: "#", maxSplits: 1).first,
           base.dropFirst(5).lowercased().hasPrefix("%2f") {
            return base.dropFirst(5).removingPercentEncoding
        }
        return address
    }

    private static func absoluteFileIdentity(_ raw: String) -> String? {
        let path = NativeAgentWorkspaceRoot.fileSpelling(raw)
        guard path.hasPrefix("/") else { return nil }
        return NativeAgentWorkspaceRoot.canonicalFileURL(URL(fileURLWithPath: path)).path
    }
}
