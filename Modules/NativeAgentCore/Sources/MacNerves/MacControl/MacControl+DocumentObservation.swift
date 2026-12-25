import Darwin
import Foundation
import NativeAgentShared
import SenseCore
import NativeAgentCore
import PersistenceCore
import DeskCore
import AppKit
import CoreGraphics
import ApplicationServices
import UserNotifications
import os
import CoreText
import ScreenCaptureKit
// Blueprint: | `MacControl+DocumentObservation.swift` | Document reading and screen text extraction within the existing observation; `MacScreenDocumentRead` carries one screen read from its first frame through the scroll to the report; a web page is read whole from its web area and never scrolled |
extension MacControl {
    func handleRead(_ body: [String: JSONValue], turn: Turn, context: MacOperationContext) async -> MacControlResult {
        let reply = MacScreenReadReply(started: now(), now: now)
        func refuse(_ code: String, _ words: String, _ extra: [String: JSONValue] = [:]) -> MacControlResult {
            var output: [String: JSONValue] = [
                "read": .bool(false),
                "status": .string(code),
                "error": .string(code),
                "message": .string(words),
            ]
            for (key, value) in extra { output[key] = value }
            return reply.result(ok: false, output, error: code)
        }
        let requestedApp = body["app"]?.trimmedString
        let requestedPath = body["path"]?.trimmedString
        if let path = requestedPath.map(NativeAgentWorkspaceRoot.fileSpelling) {
            do {
            let extraction = try await extractDocument(at: path, turn: turn)
            if Task.isCancelled { return refuse("cancelled", "The document read was cancelled.") }
            switch extraction {
            case .success(let extracted):
                let redaction = MacClipboardRead.redacted(extracted.text)
                if extracted.text.isEmpty {
                    var output: [String: JSONValue] = ["path": .string(path)]
                    if let failure = Self.attachPageCoverage(extracted, to: &output) {
                        return refuse(failure, "No document text was recovered. See page_readings.", output)
                    }
                }
                return reply.result(DocumentText(extracted, redaction: redaction, path: path))
            case .failure(let failure):
                var evidence: [String: JSONValue] = ["path": .string(path)]
                if failure == .fileNotFound {
                    evidence.merge(VerifiedPath.missingReadEvidence(URL(fileURLWithPath: path))) { _, owned in owned }
                }
                return refuse(
                    failure.rawValue,
                    MacDocumentRead.words(for: failure, path: path),
                    evidence
                )
            }
            } catch {
                let cause = error as NSError
                return refuse("file_access_failed",
                    "I couldn't open \(path): \(cause.localizedDescription). Check the file's access permissions and that its volume is connected.",
                    ["path": .string(path), "cause_domain": .string(cause.domain), "cause_code": .int(Int64(cause.code))])
            }
        }
        var target: MacAXAppInfo?
        if accessibilitySource(context: context).isTrusted() {
            if let requestedApp {
                let resolution = MacBackgroundSight.resolve(requestedApp, among: accessibilitySource(context: context).runningApps())
                guard case .matched(let app) = resolution else {
                    let code = resolution.failureCode ?? "app_not_running"
                    return refuse(code,
                        MacBackgroundSight.words(for: resolution, requested: requestedApp) ?? code,
                        ["requested_app": .string(requestedApp)])
                }
                target = app
            } else {
                target = accessibilitySource(context: context).frontmostApp()
            }
        }
        let selectedWindow = target.flatMap { accessibilitySource(context: context).windowRoot(pid: $0.processIdentifier, context: context) }
        return await readFromScreen(
            reply: reply,
            body: body,
            app: target,
            window: selectedWindow
        , turn: turn, context: context)
    }
    private func extractDocument(
        at path: String, turn: Turn
    ) async throws -> Result<MacDocumentRead.Extracted, MacDocumentRead.ExtractionFailure> {
        if let reason = MacControlSensitivePathFence.reason(forPath: path) {
            _ = reason
            return .failure(.sensitivePath)
        }
        let kind = MacDocumentRead.kind(forPath: path)
        if case .unsupported = kind { return .failure(.unsupportedType) }
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        if let reason = MacControlSensitivePathFence.reason(forPath: url.path) {
            _ = reason
            return .failure(.sensitivePath)
        }
        let data: Data
        do {
            data = try fileManagerAdapter.readData(
                at: url,
                maxBytes: MacDocumentRead.maxFileBytes + 1
            )
        } catch let error as POSIXError where error.code == .ENOENT {
            return .failure(.fileNotFound)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .failure(.fileNotFound)
        }
        guard kind == .pdf else { return MacDocumentRead.extract(data: data, kind: kind) }
        guard data.count <= MacDocumentRead.maxFileBytes else { return .failure(.fileTooLarge) }
        return await VisionKitTextRecognizer.withDocumentRequest {
            MacDocumentRead.extractPDF(data, reader: $0, version: SHA256Hex.of(data), pages: turn[PDFPagesRead.self])
        }
    }
    private func readFromScreen(
        reply: MacScreenReadReply,
        body: [String: JSONValue],
        app requestedTarget: MacAXAppInfo?,
        window selectedWindow: MacAXElementRef?,
        turn: Turn, context: MacOperationContext
    ) async -> MacControlResult {
        let passive = context.observationMode == .passive
        if let refusal = documentReadCoverRefusal(passive: passive) { return refusal }
        guard accessibilitySource(context: context).isTrusted() else { return axUntrustedResult(action: "read") }
        guard let app = requestedTarget else {
            return reply.refuse("no_window", MacDocumentRead.noWindowWords)
        }
        guard let window = selectedWindow else {
            return reply.refuse("no_window", MacDocumentRead.noWindowWords)
        }
        let deadline = now().addingTimeInterval(MacDocumentRead.deadlineSeconds)
        func walkShouldStop() -> Bool { Task.isCancelled || now() >= deadline }
        if let source = accessibilitySource(context: context) as? SystemMacAXElementSource {
            source.setMessagingTimeout(
                pid: app.processIdentifier,
                seconds: MacDocumentRead.axMessagingTimeoutSeconds
            )
        }
        defer {
            if let source = accessibilitySource(context: context) as? SystemMacAXElementSource {
                source.setMessagingTimeout(pid: app.processIdentifier, seconds: 0)
            }
        }
        let chosen: MacAXNode?, onPage: Bool
        switch chooseDocumentContainer(window: window, body: body, deadline: deadline, reply: reply, context: context) {
        case .next(let found):
            chosen = found.node
            onPage = found.onPage
        case .reply(let refusal): return refusal
        }
        guard let chosen, let container = chosen.element else { return reply.refuse("no_window", MacDocumentRead.noWindowWords) }
        let containerRole = chosen.attributes.role
        let containerFrame = walkShouldStop() ? nil : accessibilitySource(context: context).attributes(of: container, context: context)?.frame
        let scrollContainer = container
        let scrollSource = accessibilitySource(context: context)
        let takeover = MacDocumentReadTakeover()
        let observation = attentionEventSource.start { activity in
            if activity.kind.isPhysicalUserInput { takeover.mark() }
        }
        defer { observation.stop() }
        @Sendable func stopReason(_ context: MacOperationContext) async -> String? {
            if Task.isCancelled { return "cancelled" }
            if takeover.occurred { return "yielded_to_user" }
            if let refusal = await attentionActionRefusal(action: "read", body: body, turn: turn, context: context) {
                if refusal.error == "continuation_unavailable" { return "continuation_unavailable" }
                guard let status = refusal.output.objectValue?["status"]?.stringValue else { return "attention_refused" }
                return status == MacAttentionActionPermission.Refusal.deadline.rawValue ? MacDocumentRead.deadlineTruncationReason : status
            }
            if Task.isCancelled { return "cancelled" }
            if takeover.occurred { return "yielded_to_user" }
            guard let frame = containerFrame,
                  scrollSource.documentScrollTargetIsCurrent(
                    window: window, container: scrollContainer, frame: frame, pid: app.processIdentifier
                  , context: context) else { return "scroll_target_changed" }
            return nil
        }
        let reading: MacScreenDocumentRead
        switch readFirstDocumentFrame(app: app, container: container, containerRole: containerRole, containerFrame: containerFrame, onPage: onPage,
            passive: passive, deadline: deadline, walkShouldStop: walkShouldStop, reply: reply, context: context) {
        case .next(let read): reading = read
        case .reply(let refusal): return refusal
        }
        guard reading.canScroll else {
            return reply.result(documentReadOutput(reading, restored: nil))
        }
        let held = await MacBodyNerve.holding(pid: app.processIdentifier, turn: turn, context: context, expect: .hidInput) {
            if let refusal = await scrollDocumentRead(reading, walkShouldStop: walkShouldStop, stopReason: stopReason, reply: reply,
                turn: turn, context: context) { return refusal }
            let restored = await restoreDocumentScroll(reading, stopReason: stopReason, context: context)
            return reply.result(documentReadOutput(reading, restored: restored))
        }
        return held.value.recording(held.receipt)
    }
    private func documentReadCoverRefusal(passive: Bool) -> MacControlResult? {
        if passive {
            do {
                if try MacScreenLock.isCovered() {
                    return MacControlResult(ok: false, action: "read",
                        output: .object(["message": .string(MacScreenLock.passiveReply)]),
                        error: "passive_observation", durationMs: 0)
                }
            } catch {
                return MacControlResult(ok: false, action: "read",
                    output: .object(["message": .string(error.localizedDescription)]),
                    error: "screen_readiness_unavailable", durationMs: 0)
            }
        }
        return nil
    }
    private func chooseDocumentContainer(
        window: MacAXElementRef, body: [String: JSONValue], deadline: Date, reply: MacScreenReadReply, context: MacOperationContext
    ) -> MacScreenReadStep<(node: MacAXNode?, onPage: Bool)> {
        let section = body["section"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        var atDocumentRoot = false
        let search = context.holding(\.readDeadline, deadline) {
            context in MacAccessibilityReader.walk(source: accessibilitySource(context: context), root: window, limits: .deepPage,
                read: { ref, context in
                    var attributes: MacAXAttributes?
                    if section == nil, let source = self.accessibilitySource(context: context) as? SystemMacAXElementSource {
                        attributes = source.topologyAttributes(of: ref, context: context)
                    } else {
                        attributes = self.accessibilitySource(context: context).attributes(of: ref, context: context)
                    }
                    atDocumentRoot = section == nil
                        && ["AXWebArea", "AXTextArea"].contains(attributes?.role ?? "")
                    return attributes
                }, deadline: deadline, stopAtCut: true, descendInto: { _ in !atDocumentRoot }, context: context)
        }
        guard !search.truncated else {
            return .reply(reply.refuse("document_target_unreadable", """
                The document-container search was incomplete (\(search.truncationReasons.joined(separator: ", "))). No scrolling was attempted.
                """))
        }
        let candidates = search.nodes.filter { ["AXScrollArea", "AXWebArea", "AXTextArea"].contains($0.attributes.role) }
        let chosen: MacAXNode?
        if let section, !section.isEmpty {
            let matches = search.nodes.filter { $0.attributes.title?.caseInsensitiveCompare(section) == .orderedSame }
            guard matches.count == 1 else {
                return .reply(reply.refuse("document_target_ambiguous", "The named document section is absent or ambiguous. Name one readable section."))
            }
            chosen = matches.first
        } else if candidates.count > 1,
                  let focus = accessibilitySource(context: context).focusedElementPath(relativeTo: window, context: context),
                  let focused = candidates.lazy.filter({ focus.starts(with: $0.path) })
            .max(by: { $0.path.count < $1.path.count }) {
            chosen = focused
        } else {
            let documents = candidates.filter { ["AXWebArea", "AXTextArea"].contains($0.attributes.role) }
            let pool = documents.isEmpty ? candidates : documents
            let roots = pool.filter { node in
                !pool.contains { $0.path.count < node.path.count && node.path.starts(with: $0.path) }
            }
            guard roots.count <= 1 else {
                return .reply(reply.refuse("document_target_ambiguous",
                    "This window exposes several readable regions. Focus the document or name its section before reading."))
            }
            chosen = roots.first ?? search.nodes.first
        }
        let onPage = search.nodes.contains { node in
            guard let chosen, node.attributes.role == "AXWebArea" else { return false }
            return chosen.path.starts(with: node.path) || node.path.starts(with: chosen.path)
        }
        return .next((node: chosen, onPage: onPage))
    }
    private func readFirstDocumentFrame(
        app: MacAXAppInfo, container: MacAXElementRef, containerRole: String, containerFrame: MacAXFrame?, onPage: Bool, passive: Bool, deadline: Date,
        walkShouldStop: () -> Bool, reply: MacScreenReadReply, context: MacOperationContext
    ) -> MacScreenReadStep<MacScreenDocumentRead> {
        var accumulator = MacDocumentRead.Accumulator()
        let source = accessibilitySource(context: context)
        let firstFrame = MacDocumentRead.frameLines(source: source, root: container, context: context,
            shouldStop: walkShouldStop)
        if firstFrame.lines.isEmpty {
            if Task.isCancelled {
                return .reply(reply.refuse("cancelled", "The document read was cancelled before any text was read."))
            }
            let failure = firstFrame.emptyReadFailure(timedOutApp: now() >= deadline ? app.name : nil)
            return .reply(reply.refuse(failure.code, failure.words))
        }
        accumulator.absorb(firstFrame, source: source)
        let scroller: MacScroller? = passive || onPage || firstFrame.wholeText || walkShouldStop() ? nil : (source as? SystemMacAXElementSource).flatMap { source in
            source.element(container).flatMap { MacScroller.capture(source: source, element: $0, needsRestore: true, context: context) }
        }
        let canScroll = eventSink.isAvailable && (containerFrame?.h ?? 0) > 0 && scroller != nil
        var truncationReason: String? = Task.isCancelled ? "cancelled"
            : (now() >= deadline ? MacDocumentRead.deadlineTruncationReason
               : ((accumulator.remainingCharacters == 0 && !firstFrame.wholeText) || accumulator.truncated ? "char_cap" : nil))
        if onPage, truncationReason == nil, firstFrame.truncated { truncationReason = "page_larger_than_read" }
        if passive, !onPage, !firstFrame.wholeText { truncationReason = "passive_viewport_only" }
        return .next(MacScreenDocumentRead(app: app, container: container, containerRole: containerRole, containerFrame: containerFrame, onPage: onPage,
            deadline: deadline, firstFrame: firstFrame, accumulator: accumulator, scroller: scroller, canScroll: canScroll,
            truncationReason: truncationReason))
    }
    private func scrollDocumentRead(
        _ reading: MacScreenDocumentRead, walkShouldStop: () -> Bool, stopReason: @Sendable (MacOperationContext) async -> String?, reply: MacScreenReadReply,
        turn: Turn, context: MacOperationContext
    ) async -> MacControlResult? {
        let canScroll = reading.canScroll
        let containerFrame = reading.containerFrame
        let firstFrame = reading.firstFrame
        let scroller = reading.scroller
        let deadline = reading.deadline
        let container = reading.container
        if canScroll, let frame = containerFrame {
            let source = accessibilitySource(context: context)
            let delta = MacDocumentRead.scrollStepPoints(viewportHeight: frame.h)
            let centreX = frame.x + frame.w / 2
            let centreY = frame.y + frame.h / 2
            if reading.truncationReason == nil { reading.truncationReason = await stopReason(context) }
            var position = scroller?.position(context: context)
            if reading.truncationReason == nil {
                if let position {
                    reading.reachedEnd = position.atEnd == true && !firstFrame.truncated
                } else {
                    reading.truncationReason = "scroll_position_unavailable"
                }
            }
            if reading.truncationReason == nil && !reading.reachedEnd {
                do { try await eventSink.send(mouse: MacMouseEvent(phase: .move, button: .left, x: centreX, y: centreY), turn: turn, context: context) }
                catch is CancellationError { reading.truncationReason = "cancelled" }
                catch {
                    if let yield = context.driver?.takePersonYield() {
                        return reply.refuse(Self.personActive, "Nothing was sent. " + yield.why)
                    }
                    return reply.refuse("window_motor_unconfirmed", error.localizedDescription)
                }
            }
            let signals = MacWaitSignals(effects: effectObserverSource, activation: defaultMacAppActivationObserverSource(), pid: reading.app.processIdentifier)
            defer { signals.stop() }
            var shown = firstFrame
            while reading.framesRead < MacDocumentRead.maxFrames {
                if reading.truncationReason != nil || reading.reachedEnd { break }
                if let reason = await stopReason(context) { reading.truncationReason = reason; break }
                if now() >= deadline {
                    reading.truncationReason = MacDocumentRead.deadlineTruncationReason
                    break
                }
                do { try await eventSink.send(scroll: MacScrollEvent(x: centreX, y: centreY, deltaX: 0, deltaY: -delta, unit: .pixel), turn: turn, context: context) }
                catch is CancellationError { reading.truncationReason = "cancelled"; break }
                catch {
                    reading.truncationReason = context.driver?.takePersonYield().map {
                        Self.personActive + ": I stopped scrolling. " + $0.why
                    } ?? "window_motor_unconfirmed: " + error.localizedDescription
                    break
                }
                reading.steps += 1
                var observed: MacScroller.Position?
                var arrived: MacDocumentRead.Frame?
                let rows = await macSettle("document_rows", signals: signals, patience: Double(MacActClosedLoop.navigationWaitMs) / 1000) {
                    observed = scroller?.position(context: context)
                    guard let at = observed, let position, at.value > position.value else { return false }
                    let read = MacDocumentRead.frameLines(source: source, root: container, context: context, shouldStop: walkShouldStop)
                    guard read.rowsMoved(since: shown) else { return false }
                    observed = scroller?.position(context: context)
                    guard observed?.value == at.value else { return false }
                    arrived = read
                    return true
                }
                if let reason = await stopReason(context) { reading.truncationReason = reason; break }
                guard let observed else {
                    reading.truncationReason = "scroll_position_unavailable"
                    break
                }
                guard rows.isHeld, let next = arrived else {
                    reading.truncationReason = "scroll_progress_unconfirmed"
                    break
                }
                position = observed
                shown = next
                reading.framesRead += 1
                reading.framesTruncated = reading.framesTruncated || next.truncated
                reading.framesRedacted = reading.framesRedacted || next.didRedact
                reading.accumulator.absorb(next, source: source)
                if Task.isCancelled { reading.truncationReason = "cancelled"; break }
                if now() >= deadline { reading.truncationReason = MacDocumentRead.deadlineTruncationReason; break }
                if let reason = await stopReason(context) { reading.truncationReason = reason; break }
                if observed.atEnd == true && !next.truncated && !next.lines.isEmpty && !reading.accumulator.truncated {
                    reading.reachedEnd = true
                    break
                }
                if reading.accumulator.truncated || reading.accumulator.remainingCharacters == 0 {
                    reading.truncationReason = "char_cap"
                    break
                }
            }
            if !reading.reachedEnd && reading.truncationReason == nil && reading.framesRead >= MacDocumentRead.maxFrames {
                reading.truncationReason = "frame_cap"
            }
        }
        return nil
    }
    private func restoreDocumentScroll(
        _ reading: MacScreenDocumentRead, stopReason: @escaping @Sendable (MacOperationContext) async -> String?, context: MacOperationContext
    ) async -> Bool? {
        let steps = reading.steps
        let scroller = reading.scroller
        var restored: Bool?
        if steps > 0, let scroller {
            let binding = context.driver?.settlementBinding()
            let signals = MacWaitSignals(effects: effectObserverSource, activation: defaultMacAppActivationObserverSource(), pid: reading.app.processIdentifier)
            defer { signals.stop() }
            restored = await settle {
                let context = context.settling()
                return await context.holding(\.driver, binding) { context in
                    guard await stopReason(context) == nil else { return false }
                    scroller.restore(context: context)
                    let back = await macSettle("document_restored", signals: signals, patience: Double(MacActClosedLoop.navigationWaitMs) / 1000) {
                        scroller.isRestored(context: context)
                    }
                    return await stopReason(context) == nil && back.isHeld
                }
            }
        }
        return restored
    }
    private func documentReadOutput(_ reading: MacScreenDocumentRead, restored: Bool?) -> DocumentText {
        let accumulator = reading.accumulator
        let app = reading.app
        let containerRole = reading.containerRole
        let framesRead = reading.framesRead
        let steps = reading.steps
        let reachedEnd = reading.reachedEnd
        let truncationReason = reading.truncationReason
        let framesTruncated = reading.framesTruncated
        let scroller = reading.scroller
        let firstFrame = reading.firstFrame
        let canScroll = reading.canScroll
        let framesRedacted = reading.framesRedacted
        let redaction = MacClipboardRead.redacted(accumulator.text) { $0.trimmedNonEmpty }
        var document = DocumentText(text: redaction.text, source: "screen", app: MacAppSeen(app),
            truncated: truncationReason != nil || framesTruncated || accumulator.truncated || accumulator.sawGap,
            truncationReason: truncationReason, reachedEnd: reachedEnd, chars: redaction.text.count, scrollRestored: restored,
            containerRole: containerRole, frames: framesRead, scrollSteps: steps)
        let startedBelowBeginning = scroller?.start.atStart.map { !$0 }
        if startedBelowBeginning == true {
            document.truncated = true
            document.startedBelowBeginning = true
            document.message = """
                This read started where the window was scrolled, below the document's beginning. Scroll it to the top and read again for the opening.
                """
        } else if canScroll, startedBelowBeginning == nil {
            document.truncated = true
            document.truncationReason = truncationReason ?? "scroll_start_unconfirmed"
        }
        if reading.onPage {
            if !reachedEnd, truncationReason == nil {
                document.reachedEnd = nil
                document.message = MacDocumentRead.pageWords
            }
        } else if !firstFrame.wholeText && !canScroll {
            document.truncated = true
            document.truncationReason = document.truncationReason ?? "viewport_only_no_restorable_scroll"
            document.reachedEnd = false
            document.scrollable = false
            document.message = MacDocumentRead.scrollUnavailableWords
        }
        if truncationReason == MacDocumentRead.deadlineTruncationReason {
            document.timedOut = true
            document.message = MacDocumentRead.deadlineWords(app: app.name)
        }
        if accumulator.sawGap {
            document.gaps = true
            document.gapNote = "The read could not verify overlap between screenfuls. Some rows may be missing or repeated."
        }
        document.redact(redaction)
        if framesRedacted { document.redacted = true }
        return document
    }
    static func attachPageCoverage(_ document: MacDocumentRead.Extracted, to output: inout [String: JSONValue]) -> String? {
        if let pages = document.pages {
            output["document_pages"] = .int(Int64(pages))
            output["page_readings"] = .array(document.pageReadings.map { .string($0.gap ?? $0.source) })
            if let page = document.incompleteFromPage { output["incomplete_from_page"] = .int(Int64(page)) }
            if !document.text.isEmpty, document.truncated {
                output["partial"] = .bool(true)
                output["message"] = .string("Only part of the PDF text was recovered. See page_readings for coverage.")
            }
        }
        if !document.pagesWithoutText.isEmpty {
            output["pages_without_text"] = .array(document.pagesWithoutText.map { .int(Int64($0)) })
        }
        guard document.text.isEmpty else { return nil }
        return document.hasIncompletePageCoverage ? "incomplete_document" : "no_text_in_document"
    }

    static func attachRedaction(
        _ redaction: MacClipboardRead.Redaction,
        to output: inout [String: JSONValue]
    ) {
        output["redacted"] = .bool(redaction.didRedact)
        guard redaction.didRedact else { return }
        output["redactions"] = .array(redaction.redactedLines.map { line in
            .object(["line": .int(Int64(line.line)), "reason": .string(line.reason)])
        })
    }
}

private enum MacScreenReadStep<Value> {
    case next(Value)
    case reply(MacControlResult)
}

private struct MacScreenReadReply {
    let started: Date
    let now: @Sendable () -> Date
    func result(ok: Bool, _ output: [String: JSONValue], error: String? = nil) -> MacControlResult {
        return MacControlResult(
            ok: ok,
            action: "read",
            output: .object(output),
            error: error,
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        )
    }
    func result(_ document: DocumentText) -> MacControlResult {
        MacControlResult(document, action: "read", durationMs: Int(now().timeIntervalSince(started) * 1000))
    }
    func refuse(_ code: String, _ words: String) -> MacControlResult {
        result(
            ok: false,
            [
                "read": .bool(false),
                "source": .string("screen"),
                "status": .string(code),
                "error": .string(code),
                "message": .string(words),
            ],
            error: code
        )
    }
}

private final class MacScreenDocumentRead {
    let app: MacAXAppInfo
    let container: MacAXElementRef
    let containerRole: String
    let containerFrame: MacAXFrame?
    let onPage: Bool
    let deadline: Date
    let firstFrame: MacDocumentRead.Frame
    let scroller: MacScroller?
    let canScroll: Bool
    var accumulator: MacDocumentRead.Accumulator
    var framesTruncated: Bool
    var framesRedacted: Bool
    var framesRead: Int
    var steps: Int
    var truncationReason: String?
    var reachedEnd: Bool

    init(app: MacAXAppInfo, container: MacAXElementRef, containerRole: String, containerFrame: MacAXFrame?, onPage: Bool, deadline: Date,
         firstFrame: MacDocumentRead.Frame, accumulator: MacDocumentRead.Accumulator,
         scroller: MacScroller?, canScroll: Bool, truncationReason: String?) {
        self.app = app
        self.container = container
        self.containerRole = containerRole
        self.containerFrame = containerFrame
        self.onPage = onPage
        self.deadline = deadline
        self.firstFrame = firstFrame
        self.accumulator = accumulator
        self.framesTruncated = firstFrame.truncated
        self.framesRedacted = firstFrame.didRedact
        self.scroller = scroller
        self.canScroll = canScroll
        self.framesRead = 1
        self.steps = 0
        self.truncationReason = truncationReason
        self.reachedEnd = firstFrame.wholeText && truncationReason == nil
    }
}
