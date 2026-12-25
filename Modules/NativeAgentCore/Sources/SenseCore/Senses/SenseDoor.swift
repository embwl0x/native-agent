import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SenseDoor.swift` | Routes admitted sense reads and retains views for follow-up reads |

public enum SenseDoor {

    public static func read(
        corner: SenseCorner, address: String?, input: [String: JSONValue], scope: String = "",
        nativeCorner: SenseCorner? = nil,
        nativeReadSupported: Bool = true,
        fileAlreadyReadable: Bool = false,
        operation: SenseReadOperation,
        raw: @escaping @Sendable (SenseReadOperation) async throws -> JSONValue,
        material: @escaping @Sendable (JSONValue, SenseReadOperation) async throws -> SenseMaterial
    ) async throws -> JSONValue {
        let bundle: String? = if case .app(let bundle) = corner { bundle } else { nil }
        let capture = SenseAppReadCapture(bundleID: bundle)
        var operation = operation
        operation.appCapture = capture
        return try await readCaptured(corner: corner, address: address, input: input, scope: scope,
                nativeCorner: nativeCorner, nativeReadSupported: nativeReadSupported, fileAlreadyReadable: fileAlreadyReadable,
                operation: operation, raw: raw, material: material)
    }

    private static func readCaptured(
        corner: SenseCorner, address: String?, input: [String: JSONValue], scope: String,
        nativeCorner: SenseCorner?, nativeReadSupported: Bool, fileAlreadyReadable: Bool,
        operation: SenseReadOperation,
        raw: @escaping @Sendable (SenseReadOperation) async throws -> JSONValue,
        material: @escaping @Sendable (JSONValue, SenseReadOperation) async throws -> SenseMaterial
    ) async throws -> JSONValue {
        guard !operation.options.raw, input["raw"] != .bool(true), operation.options.verifyingActCorner != corner else {
            return try await readView(corner: corner, address: address, input: input, scope: scope,
                record: nil, nativeReadSupported: nativeReadSupported, operation: operation, raw: raw, material: material)
        }
        let record: SenseRecord?
        do {
            record = try await selectedRecord(for: corner, nativeCorner: nativeCorner)
        } catch is CancellationError { throw CancellationError() }
        catch {
            let failure = SenseFailure(error, code: "registry_failure")
            let fields = failure.failureEvidence().merging([
                "ok": .bool(false), "error_code": .string(failure.code), "error": .string(failure.message),
                "remedy": failure.remedy ?? Repair.reconcile(
                    instruction: "Inspect and repair the sense registry failure; no sense page was served.",
                    nextCall: .object(["tool": .string("app"), "input": .object(["page": .string("senses")])])),
                "sense_provenance": .string("sense registry unavailable: \(failure.code); no sense page served"),
            ]) { _, owned in owned }
            return .object(fields)
        }
        var readInput = input
        if case .app = corner, input["wrong"] == .bool(true) { readInput.removeValue(forKey: "wrong") }
        let result = try await readView(corner: corner, address: address, input: readInput, scope: scope,
            record: record, nativeReadSupported: nativeReadSupported, operation: operation, raw: raw, material: material)
        guard isSuccessfulRaw(result) else { return result }
        if input["wrong"] == .bool(true) {
            if case .fileKind = corner, fileAlreadyReadable {
                return growthReply(result, note: "This file is readable by today's reader; a rejected text view does not grow a file sense.")
            }
            return growthReply(result, note: """
                Noted. Fix it now: write how \(corner.key) should read with app sense.make (it runs on this place and shows you the page; keep:true makes \
                it stay).
                """)
        }
        return result
    }

    private static func growthReply(_ raw: JSONValue, note: String) -> JSONValue {
        if case .string(let text) = raw { return .string(text + "\n" + note) }
        if case .object(var fields) = raw { fields["sense_growth"] = .string(note); return .object(fields) }
        return .object(["raw": raw, "sense_growth": .string(note)])
    }

    private static func readView(
        corner: SenseCorner, address: String?, input: [String: JSONValue], scope: String,
        record: SenseRecord?, nativeReadSupported: Bool,
        operation: SenseReadOperation,
        raw: @escaping @Sendable (SenseReadOperation) async throws -> JSONValue,
        material: @escaping @Sendable (JSONValue, SenseReadOperation) async throws -> SenseMaterial
    ) async throws -> JSONValue {
        if operation.options.verifyingActCorner == corner {
            return signedRaw(try await raw(operation), line: "raw view · builtin-chrome · site act verification")
        }
        guard !operation.options.raw else { return try await raw(operation) }
        let registry = SensesHub.shared.registry
        if let continued = try await continueAppView(corner: corner, input: input, scope: scope, record: record,
                                                      operation: operation, registry: registry) {
            return continued
        }
        if record?.status != .on { SenseDoorViews.shared.forget(corner: corner, scope: scope) }
        let source = DoorSource(corner: corner, input: input, address: address, scope: scope, raw: raw, material: material)
        if case .app = corner, case .object(let result) = try await source.rawResult(operation: operation),
           result["ok"] == .bool(true), case .object(let observation)? = result["detail"],
           observation["status"] == .string("ok"),
           observation["running"] == .bool(false)
                || (observation["running"] == .bool(true) && observation["windows"] == .int(0)) {
            SenseDoorViews.shared.forget(corner: corner, scope: scope)
            return .object(result)
        }
        if let record, record.status == .unavailable, input["raw"] != .bool(true) {
            return senseFailure(
                SenseFailure(code: "sense_unavailable", message: record.unavailableReason ?? "Sense is unavailable; repair it and switch it on to retry."),
                record: record
            )
        }
        guard input["raw"] != .bool(true), input["wrong"] != .bool(true),
              let record, record.status == .on, nativeReadSupported || record.language != .native else {
            return try await readRawView(corner: corner, address: address, input: input, scope: scope,
                                         operation: operation, source: source)
        }
        if record.language == .native {
            return try await readNativeView(corner: corner, address: address, input: input, scope: scope,
                                            record: record, operation: operation, registry: registry, source: source)
        }
        return try await readAuthoredView(corner: corner, address: address, input: input, scope: scope,
                                         record: record, operation: operation, source: source)
    }

    @concurrent private static func continueAppView(corner: SenseCorner, input: [String: JSONValue], scope: String,
                                        record: SenseRecord?, operation: SenseReadOperation,
                                        registry: FileSenseRegistry?) async throws -> JSONValue? {
        if case .app = corner, input["raw"] != .bool(true), input["wrong"] != .bool(true),
           case .string(let requested)? = input["__sense_address"],
           requested.hasPrefix("{"), case .object(let cursor) = try JSONValue.parse(Data(requested.utf8)),
           cursor["__sense_screen_frame"] != nil {
            guard let record, record.language == .native, record.status == .on,
                  let served = SenseDoorViews.shared.latest.reversed().first(where: {
               $0.scope == scope && $0.page.corner == corner && $0.record.id == record.id
                   && $0.record.version == record.version && ($0.page.more == requested || $0.page.address == requested)
            }), let fullPage = served.fullPage else {
                throw SenseFailure(code: "screen_snapshot_unavailable", message: """
                    That screen snapshot is no longer available. Read the app again for a current page; the old cursor was not applied to a new window.
                    """)
            }
            var page = served.page
            if page.address != requested {
                page = try SenseNativePages.window(fullPage, arguments: cursor)
                page.address = requested
            }
            if case .app(let bundle) = corner, case .accessibility(let tree)? = served.capturedMaterial {
                operation.appCapture?.record(bundleID: bundle, tree: tree)
            }
            try await recordRead(record, registry: registry, turn: operation.turn)
            var provenance = SenseProvenance(record: record); provenance.uses += 1
            SensesHub.shared.didServe(provenance, reads: operation.senseReads)
            SenseDoorViews.shared.remember(page, record: record, scope: scope,
                materialRef: served.materialRef, readInput: served.readInput, capturedMaterial: served.capturedMaterial,
                fullPage: fullPage, growthCheck: served.growthCheck, turn: operation.turn)
            var fields: [String: JSONValue] = [
                "ok": .bool(true),
                "text": .string(render(page, provenance: provenance, readContent: operation.readContent)),
                "sense_place": .string(page.address),
            ]
            if let more = page.more { fields["sense_more"] = .string(more) }
            return .object(fields)
        }
        return nil
    }

    private static func readRawView(corner: SenseCorner, address: String?, input: [String: JSONValue], scope: String,
                                    operation: SenseReadOperation, source: DoorSource) async throws -> JSONValue {
        let result = try await source.rawResult(operation: operation)
        let rememberBinary = if case .fileKind = corner, case .object(let fields) = result,
                                fields["error_code"] == .string("binary_file"),
                                case .object(let next)? = fields["next_call"], case .object(let call)? = next["input"] {
            call["action"] == .string("sense.make")
        } else { false }
        let rememberRaw = input["raw"] == .bool(true) && isSuccessfulRaw(result)
        if rememberRaw, case .fileKind = corner {
            guard case .object(let fields) = result, fields["ok"] == .bool(true),
                  case .string? = fields["path"], case .string? = fields["content"] else { return result }
        }
        if rememberBinary || rememberRaw {
            let captured = try await source.material(for: corner, address: address, operation: operation)
            let page = try await source.page(for: corner, address: address, operation: operation)
            let reader = SenseRecord(id: "raw", corner: corner, status: .draft, language: .native, origin: .builtIn, entry: nil, createdAt: Date())
            SenseDoorViews.shared.remember(page, record: reader, scope: scope,
                materialRef: address, readInput: input, capturedMaterial: captured, turn: operation.turn)
        }
        if case .fileKind = corner {
            let reason = input["wrong"] == .bool(true) ? "view marked wrong"
                : input["raw"] == .bool(true) ? "requested"
                : "no enabled sense for \(corner.key)"
            var served = rawView(result, reason: reason, reader: input["__sense_reader"] == .string("read") ? "builtin-document" : "builtin-files")
            if isSuccessfulRaw(result), case .object(var fields) = served {
                fields["sense_place"] = .string(address ?? corner.key)
                served = .object(fields)
            }
            return served
        }
        let reason = input["wrong"] == .bool(true) ? "view reported wrong"
            : input["raw"] == .bool(true) ? "requested" : "sense unavailable or switched off"
        let reader: String = switch corner {
        case .app: input["__sense_reader"] == .string("read") ? "builtin-document" : "builtin-screen"
        case .site: input["__sense_action"] == .string("web.read") ? "builtin-web"
            : [JSONValue.string("browser.text"), .string("browser.links")].contains(input["__sense_action"] ?? .null) ? "builtin-browser" : "builtin-chrome"
        case .stream(id: "web"): "builtin-web"
        case .stream(id: "browser"): "builtin-browser"
        default: corner.key
        }
        return signedRaw(result, line: "raw view · \(reader) · \(reason)")
    }

    @concurrent private static func readNativeView(corner: SenseCorner, address: String?, input: [String: JSONValue], scope: String,
                                       record: SenseRecord, operation: SenseReadOperation, registry: FileSenseRegistry?,
                                       source: DoorSource) async throws -> JSONValue {
        let result = try await source.rawResult(operation: operation)
        guard isSuccessfulRaw(result) else {
            let verdict = result.objectValue?["status"] == .string("refused") ? "refused this read" : "failed on this read"
            if case .fileKind = corner { return rawView(result, reason: "today's reader " + verdict) }
            return signedRaw(result, line: "raw view · \(record.id) reader " + verdict)
        }
        let page = try await source.page(for: corner, address: address, operation: operation)
        if case .site = corner, case .string(let requested)? = input["__sense_address"], requested.hasPrefix("site:"),
           requested.split(separator: "#", maxSplits: 1).first.map(String.init) != page.address {
            return signedRaw(.object(["status": .string("failed"), "error": .string("page_changed"),
                "effects": .string("none"), "reason": .string("This reading place belongs to a different page; read the held tab again.")]),
                line: "raw view · captured Chrome page identity disagrees with the requested place; no native page was served")
        }
        try await recordRead(record, registry: registry, turn: operation.turn)
        var provenance = SenseProvenance(record: record)
        provenance.uses += 1
        SensesHub.shared.didServe(provenance, reads: operation.senseReads)
        let fullPage: NativePage? = if case .app = corner { try await source.fullPage(operation: operation) } else { nil }
        let captured: SenseMaterial?
        if case .app(let bundle) = corner, let tree = operation.appCapture?.tree(bundleID: bundle) {
            captured = .accessibility(tree)
        } else if record.id == "builtin-chrome" {
            captured = try await source.material(for: corner, address: address, operation: operation)
        } else { captured = await source.captured }
        SenseDoorViews.shared.remember(
            page,
            record: record,
            scope: scope,
            materialRef: address,
            readInput: input,
            capturedMaterial: captured,
            fullPage: fullPage, turn: operation.turn
        )
        if let requested = input["__sense_address"], case .string(let address) = requested,
           address.hasPrefix("{"), case .object(let fields) = try JSONValue.parse(Data(address.utf8)),
           fields["__sense_text_offset"] != nil {
            return .string(render(page, provenance: provenance, readContent: operation.readContent)
                + (SenseScreenThings.captureStatus(in: result).map { "\n" + $0 } ?? ""))
        }
        if case .string(let text) = result { return .string("Place: \(page.address)\n" + text + "\n" + provenance.line(now: Date(), readContent: operation
            .readContent)) }
        if case .object(var fields) = result {
            if case .app = corner {
                if input["structured"] == .bool(true) { fields["things"] = try JSONValue.parse(JSONEncoder().encode(page.things)) }
                fields["folded"] = .array(page.folded.map(JSONValue.string))
                if let more = page.more { fields["sense_more"] = .string(more) }
            }
            if SenseScreenThings.text(in: result) != nil {
                fields["text"] = .string(page.text + screenContinuationText(page)
                    + (SenseScreenThings.captureStatus(in: result).map { "\n" + $0 } ?? ""))
            }
            if case .object(var detail)? = fields["detail"] {
                detail.removeValue(forKey: "ax_content")
                if detail.removeValue(forKey: "native_page") != nil {
                    detail["pixel_capture_status"] = nil
                    if fields["things"] == nil { detail["things_count"] = .int(Int64(page.things.count)) }
                }
                fields["detail"] = .object(detail)
            }
            fields["sense_place"] = .string(page.address)
            fields["sense_provenance"] = .string(provenance.line(now: Date(), readContent: operation.readContent))
            return .object(fields)
        }
        return .object(["raw": result, "sense_place": .string(page.address), "sense_provenance": .string(provenance.line(now: Date(), readContent: operation
            .readContent))])
    }

    private static func readAuthoredView(corner: SenseCorner, address: String?, input: [String: JSONValue], scope: String,
                                         record: SenseRecord, operation: SenseReadOperation, source: DoorSource) async throws -> JSONValue {
        do { _ = try await source.material(for: corner, address: address, operation: operation) }
        catch is CancellationError { throw CancellationError() }
        catch {
            return senseFailure(SenseFailure(error, code: "source_unavailable"), record: record)
        }
        guard let runner = SensesHub.shared.runner else {
            return senseFailure(SenseFailure(code: "runner_unavailable", message: "The sense runner is unavailable."), record: record)
        }
        var readOperation = operation
        readOperation.options.raw = true; readOperation.perform = nil
        let requested: String? = if case .string(let value)? = input["__sense_address"] { value } else { address }
        let outcome = await runner.run(record, request: .read(address: requested), source: source, operation: readOperation)
        switch outcome {
        case .page(var page, let provenance):
            guard page.corner == corner, page.text.utf8.count <= NativePage.maximumTextBytes else {
                return senseFailure(SenseFailure(code: "bad_output", message: "The sense returned an invalid page."), record: record)
            }
            if !record.verbsEnabled || record.origin == .shared {
                for index in page.things.indices {
                    page.things[index].verbs = record.verbsEnabled ? page.things[index].verbs.filter(record.verbs.contains) : []
                }
            }
            SensesHub.shared.didServe(provenance, reads: operation.senseReads)
            let captured: SenseMaterial? = switch corner {
            case .app, .site: try await source.material(for: corner, address: address, operation: operation)
            default: await source.captured
            }
            var onward: [String: JSONValue]?
            if case .site = corner, page.more != nil || !page.folded.isEmpty,
               case .pageSnapshot(.object(let snapshot))? = captured, let tab = snapshot["tabId"] {
                var call = input.filter { ["scope", "find", "max_nodes", "max_text_chars"].contains($0.key) }
                call["tab_id"] = tab
                if let more = page.more, let cursor = snapshot["readMore"],
                   let place = SenseNativePages.chromeContinuation(snapshot, cursor: cursor, scope: scope, alias: more) {
                    call["more"] = .string(place)
                } else {
                    call["raw"] = .bool(true)
                    call["more"] = input["__sense_address"]
                }
                onward = call
            }
            SenseDoorViews.shared.remember(
                page,
                record: record,
                scope: scope,
                materialRef: address,
                readInput: input,
                capturedMaterial: captured, turn: operation.turn
            )
            if case .site = corner, case .object(var fields) = try await source.rawResult(operation: operation) {
                let servedText = render(page, provenance: provenance, readContent: operation.readContent)
                if record.origin != .builtIn { fields.removeValue(forKey: "text"); fields.removeValue(forKey: "element_more") }
                fields["sense_page"] = .string(servedText)
                fields["source_bytes"] = fields["bytes"]
                fields["bytes"] = .int(Int64(servedText.utf8.count))
                fields["has_more"] = .bool(page.more != nil || !page.folded.isEmpty || fields["has_more"] == .bool(true))
                if let more = page.more { fields["sense_more"] = .string(more) }
                if let onward { fields["next"] = .object(onward) }
                fields["sense_place"] = .string(page.address)
                fields["sense_provenance"] = .string(provenance.line(now: Date(), readContent: operation.readContent))
                return .object(fields)
            }
            if case .fileKind = corner {
                guard var fields = await source.fileEnvelope() else {
                    return senseFailure(SenseFailure(code: "bad_output", message: "The sense file read has no material receipt."), record: record)
                }
                let hasMore = page.more != nil || !page.folded.isEmpty
                fields["has_more"] = .bool(hasMore)
                fields["truncated"] = .bool(hasMore)
                if let more = page.more { fields["next"] = .string(more) }
                fields["sense_page"] = .string(render(page, provenance: provenance, readContent: operation.readContent))
                fields["sense_place"] = .string(page.address)
                fields["sense_provenance"] = .string(provenance.line(now: Date(), readContent: operation.readContent))
                return .object(fields)
            }
            let served = render(page, provenance: provenance, readContent: operation.readContent)
            if case .app = corner, case .object(let observed) = try await source.rawResult(operation: operation) {
                let seen = observed["detail"]?.objectValue ?? [:]
                var detail: [String: JSONValue] = [:]
                detail["coverage"] = seen["coverage"]
                if let status = seen["pixels"]?.objectValue?["status"] { detail["pixels"] = .object(["status": status]) }
                if observed["partial"] == .bool(true) || !detail.isEmpty {
                    var fields: [String: JSONValue] = ["ok": .bool(true), "text": .string(served)]
                    if observed["partial"] == .bool(true) { fields["partial"] = .bool(true) }
                    if !detail.isEmpty { fields["detail"] = .object(detail) }
                    return .object(fields)
                }
            }
            return .string(served)
        case .failed(let failure):
            return senseFailure(failure, record: record)
        case .acted:
            return senseFailure(SenseFailure(code: "bad_output", message: "The sense acted instead of returning a page."), record: record)
        }
    }

    public static func selectedRecord(for corner: SenseCorner, nativeCorner: SenseCorner? = nil) async throws -> SenseRecord? {
        try await SensesHub.shared.waitUntilReady()
        guard let registry = SensesHub.shared.registry else {
            throw SenseFailure(code: "registry_unavailable", message: """
                The sense registry is not installed. Repair runtime assembly before reading through a sense; raw:true explicitly reads the source.
                """)
        }
        let records = try await registry.all()
        if let exact = records.first(where: { $0.corner == corner && $0.status == .on }) { return exact }
        if let unavailable = records.first(where: { $0.corner == corner && $0.status == .unavailable }) { return unavailable }
        if records.contains(where: { $0.corner == corner && $0.status == .off }) { return nil }
        guard let generic = nativeCorner ?? BuiltInSenses.fallbackCorner(for: corner), generic != corner else { return nil }
        return records.first { $0.corner == generic && ($0.status == .on || $0.status == .unavailable) }
    }

    public static func signedRaw(_ result: JSONValue, line: String) -> JSONValue {
        if case .string(let text) = result { return .string(text + "\n" + line) }
        if case .object(var fields) = result { fields["sense_provenance"] = .string(line); return .object(fields) }
        return .object(["raw": result, "sense_provenance": .string(line)])
    }

    private static func recordRead(_ record: SenseRecord, registry: FileSenseRegistry?, turn: Turn?) async throws {
        try await registry?.recordUse(senseID: record.id, version: record.version, turn: turn)
    }

    private static func isSuccessfulRaw(_ result: JSONValue) -> Bool {
        if case .object(let fields) = result {
            return fields["ok"] != .bool(false) && fields["status"] != .string("failed")
                && ["error", "error_code"].allSatisfy { fields[$0] == nil || fields[$0] == .null }
        }
        return true
    }

    private static func rawView(_ result: JSONValue, reason: String, reader: String = "builtin-files") -> JSONValue {
        signedRaw(result, line: "raw view · " + reader + " · " + reason)
    }

    public static func render(_ page: NativePage, provenance: SenseProvenance, readContent: OwnedProgramRunner.ReadContent? = nil) -> String {
        if SenseScreenThings.isNativeScreenPage(page) {
            let text = provenance.senseID == "builtin-screen"
                ? page.text.components(separatedBy: "\n").filter { $0 != SenseScreenThings.accessibilityReadLine }.joined(separator: "\n")
                : page.text
            var lines = ["Place: \(page.address)", text + screenContinuationText(page)]
            lines.append(provenance.line(now: Date(), readContent: readContent))
            return lines.joined(separator: "\n")
        }
        var lines = ["Place: \(page.address)", page.title + " [" + page.address + "]", page.text]
        let normalizedText = page.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let itemNames = Set(page.things.map(\.name))
        let bodyText = page.text.split(separator: "\n").filter { !itemNames.contains(String($0)) }
            .joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        lines += page.things.map { thing in
            "\(thing.name) [\(thing.address)]"
                + (thing.detail.flatMap {
                    let detail = $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    guard !detail.isEmpty else { return nil }
                    return normalizedText.contains(detail) || bodyText.contains(detail) ? nil : ": " + $0
                } ?? "")
                + (thing.verbs.isEmpty ? "" : " · " + thing.verbs.joined(separator: ", "))
        }
        if page.things.contains(where: { !$0.verbs.isEmpty }) {
            lines.append("Act: app {action: \"sense.\(provenance.senseID).<verb>\", args: {address: \"<thing's [address]>\"}}")
        }
        if !page.folded.isEmpty { lines.append("Folded: " + page.folded.joined(separator: ", ")) }
        if let more = page.more { lines.append("More: " + more) }
        lines.append("Read: app {page: \"\(page.corner.key)\", item: \"\(page.address)\"}")
        let provenanceLine = provenance.line(now: Date(), readContent: readContent)
        let text = lines.filter { !$0.isEmpty }.joined(separator: "\n")
        return text + "\n" + provenanceLine
    }

    private static func screenContinuationText(_ page: NativePage) -> String {
        var lines: [String] = []
        if !page.folded.isEmpty { lines.append("Folded: " + page.folded.joined(separator: ", ")) }
        if let more = page.more {
            lines.append("More: " + more)
            let item = (try? JSONValue.string(more).serialize(pretty: false)) ?? "\"\""
            lines.append("Continue: app {page: \"\(page.corner.key)\", item: " + item + "}")
        }
        return lines.isEmpty ? "" : "\n" + lines.joined(separator: "\n")
    }

    private static func senseFailure(_ failure: SenseFailure, record: SenseRecord) -> JSONValue {
        let read = JSONValue.object(["tool": .string("app"), "input": .object(["action": .string("sense.versions"),
            "args": .object(["sense_id": .string(record.id)])])])
        let remedy: JSONValue
        if let owned = failure.remedy {
            remedy = owned
        } else if failure.code == "cancelled" {
            remedy = .object(["kind": .string("inspect"), "next_call": read, "instruction": .string("The read stopped. No sense page was served.")])
        } else if failure.code == "bad_input" {
            remedy = .object(["kind": .string("correct_arguments"), "instruction": .string(failure.message)])
        } else {
            remedy = Repair.remedy(owner: "sense \(record.id) v\(record.version)", nextCall: read, tap: nil,
            instruction: """
                Read this sense's retained versions and failure. Reread the original place with raw:true, then revise its code with sense.make for place \
                \(record.corner.key); inspect the trial's page, then keep that exact trial_id and digest with keep:true. Do not turn a sense the user switched off \
                back on yourself.
                """)
        }
        return .object(failure.failureEvidence().merging(["ok": .bool(false),
            "error_code": .string(failure.code), "error": .string(failure.message),
            "sense_id": .string(record.id), "sense_version": .int(Int64(record.version)),
            "remedy": remedy,
            "sense_provenance": .string("sense \(record.id) v\(record.version) unavailable: \(failure.code); no sense page served")]) { _, owned in owned })
    }
}
