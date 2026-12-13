import CoreGraphics
import AppKit
import Foundation
import Observation
import NativeAgentShared
// Blueprint: | `TranscriptDocumentController+Interactions.swift` | Hit testing, hover, reveal, find and message actions |

extension TranscriptDocumentController {
    private func hit(atViewPoint point: NSPoint) -> (fragment: NSTextLayoutFragment, block: Int)? {
        let origin = textView.textContainerOrigin
        guard let fragment = layout.textLayoutFragment(for: CGPoint(x: point.x - origin.x, y: point.y - origin.y)) else { return nil }
        let character = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        guard let block = block(atCharacter: character), block < shown.blocks.count else { return nil }
        return (fragment, block)
    }

    private func actionable(_ block: TranscriptBlock) -> TranscriptMessageReference? {
        guard block.allowsMessageActions else { return nil }
        guard ["user", "assistant", "system"].contains(block.role) else { return nil }
        return TranscriptMessageReference(session: sessionID, id: block.messageID, role: block.role,
            action: data.actions.first { $0.message == block.messageID })
    }

    func menuTarget(atViewPoint point: NSPoint) -> TranscriptMenuTarget? {
        guard let hit = hit(atViewPoint: point) else { return nil }
        let block = shown.blocks[hit.block]
        var code: String?
        if case .code = block.kind { code = block.id }
        return TranscriptMenuTarget(message: actionable(block), codeBlockID: code)
    }

    func toggleFold(atViewPoint point: NSPoint) -> Bool {
        guard let hit = hit(atViewPoint: point), hit.fragment is TranscriptFoldFragment else { return false }
        let group = shown.blocks[hit.block].messageID
        setFold(group, open: !folds.openFolds.contains(group))
        return true
    }


    func reveal(_ asked: TranscriptReveal) {
        guard asked.session == sessionID else { return }
        pendingPlace = nil
        if completeDocument, shown.blocks.isEmpty { revealMissing(); return }
        guard !pendingOpen else { pendingReveal = asked; return }
        pendingReveal = nil
        let positions = shown.blocks.indices.filter { shown.blocks[$0].messageID == asked.message }
        guard let first = positions.first else {
            if completeDocument { revealMissing() } else { withCompleteDocument { [weak self] in self?.reveal(asked) } }
            return
        }
        let text = storage.string as NSString
        var position = first
        var landing = NSRange(location: start(first), length: lengths[first])
        if let passage = asked.passage, !passage.isEmpty {
            for candidate in positions {
                let found = text.range(of: passage, options: .caseInsensitive,
                                       range: NSRange(location: start(candidate), length: lengths[candidate]))
                if found.location != NSNotFound { position = candidate; landing = found; break }
            }
        }
        if let group = shown.blocks[position].foldGroup, !folds.openFolds.contains(group) { setFold(group, open: true) }
        guard let location = location(at: landing.location) else { pendingReveal = asked; return }
        layout.ensureLayout(for: NSTextRange(location: location))
        guard let frame = layout.textLayoutFragment(for: location)?.layoutFragmentFrame else { pendingReveal = asked; return }
        readerMove {
            let reading = clip.bounds.height - scrollView.contentInsets.top - scrollView.contentInsets.bottom
            scroll(toOriginY: frame.midY + textView.textContainerOrigin.y - scrollView.contentInsets.top - reading / 2)
            layout.textViewportLayoutController.layoutViewport()
        }
        if textView.window != nil { textView.showFindIndicator(for: landing) }
    }

    func restorePlace() {
        guard let place = pendingPlace, !pendingOpen else { return }
        guard let position = index[place.block], shown.blocks[position].messageID == place.message,
              shown.blocks[position].foldGroup.map({ folds.openFolds.contains($0) }) != false,
              !hiddenLive.contains(place.block), let location = location(at: start(position)) else {
            if placeScript == nil { placeScript = appliedScript } else if placeScript != appliedScript { pendingPlace = nil }
            return
        }
        pendingPlace = nil
        layout.ensureLayout(for: NSTextRange(location: location))
        guard let frame = layout.textLayoutFragment(for: location)?.layoutFragmentFrame else { return }
        moving {
            scroll(toOriginY: frame.minY + textView.textContainerOrigin.y - scrollView.contentInsets.top)
            layout.textViewportLayoutController.layoutViewport()
        }
        following = reachesEnd ?? following
        if following { landAtEnd() }
        didMove()
    }

    func topPlace() -> TranscriptPlace? {
        guard let viewport = layout.textViewportLayoutController.viewportRange else { return nil }
        let originY = textView.textContainerOrigin.y
        let top = readingTop
        var place: TranscriptPlace?
        _ = layout.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            guard fragment.layoutFragmentFrame.maxY + originY > top else { return true }
            let character = self.content.offset(from: self.content.documentRange.location, to: fragment.rangeInElement.location)
            if let block = self.block(atCharacter: character), self.shown.blocks.indices.contains(block) {
                let found = self.shown.blocks[block]
                place = TranscriptPlace(message: found.messageID, block: found.id)
            }
            return false
        }
        return place
    }

    func revealMissing() {
        pendingReveal = nil
        showToast("That message is no longer in this conversation.")
    }

    func revealIfAsked() {
        if let asked = pendingReveal, !pendingOpen, shown.blocks.contains(where: { $0.messageID == asked.message }) {
            reveal(asked)
        }
    }

    func goToLatest() {
        guard !pendingOpen else { return }
        following = true
        readerMove { landAtEnd() }
    }

    func find(_ action: NSTextFinder.Action) {
        withCompleteDocument { [weak self] in
            guard let self else { return }
            if action == .showFindInterface { self.textView.window?.makeFirstResponder(self.textView) }
            self.textView.findInCompleteDocument(action)
        }
    }

    func withCompleteDocument(_ action: @escaping @MainActor () -> Void) {
        if completeDocument { action(); return }
        completeActions.append(action)
        requestCompleteDocument()
    }

    var hasPendingDocumentCommand: Bool { !completeActions.isEmpty }

    func requestCompleteDocument() {
        if !completeDocument {
            completeRequested = true
            model.waitingForCompleteDocument = true
        }
        guard !completeHeld else { return }
        completeHeld = true
        send(.transcriptReceipt(reader: readerID, receipt: .complete))
    }


    func hover(atViewPoint point: NSPoint?) {
        guard !model.barHovered else { return }
        if let point, let reach = hoverReach, model.hover != nil, reach.contains(point.y) { return }
        guard let point, let hit = hit(atViewPoint: point) else {
            setHover(nil, code: nil)
            return
        }
        let block = shown.blocks[hit.block]
        let origin = textView.textContainerOrigin
        var code: TranscriptCodeCopy?
        if let fragment = hit.fragment as? TranscriptCodeFragment {
            let y = fragment.layoutFragmentFrame.minY + origin.y + fragment.topGap + fragment.headerHeight / 2
            let x = origin.x + containerWidth - TranscriptMetrics.gutter - TranscriptMetrics.codePadH
            code = TranscriptCodeCopy(blockID: block.id, anchor: hostPoint(NSPoint(x: x, y: y)))
        }
        guard let message = actionable(block) else {
            setHover(nil, code: code)
            return
        }
        var last = hit.block
        while last + 1 < shown.blocks.count, shown.blocks[last + 1].messageID == message.id { last += 1 }
        guard let location = location(at: start(last)), let fragment = layout.textLayoutFragment(for: location) else {
            setHover(nil, code: code)
            return
        }
        if last + 1 < shown.blocks.count, case .attachment = shown.blocks[last + 1].kind {
            setHover(nil, code: code)
            return
        }
        var seatsRight = false
        if case .user = shown.blocks[hit.block].kind { seatsRight = true }
        let bottom = fragment.layoutFragmentFrame.maxY + origin.y
        let x = origin.x + (seatsRight ? containerWidth - TranscriptMetrics.gutter : TranscriptMetrics.gutter)
        let anchor = hostPoint(NSPoint(x: x, y: bottom + 2))
        setHover(TranscriptHover(message: message, canRetry: canRegenerate(message), seatsRight: seatsRight, anchor: anchor), code: code)
        hoverReach = bottom...(bottom + NativeAgentShellLayout.hoverBarStrip)
    }

    func rehover() {
        guard let window = textView.window else { return }
        let point = textView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        hover(atViewPoint: textView.visibleRect.contains(point) ? point : nil)
    }

    private func hostPoint(_ point: NSPoint) -> CGPoint {
        let converted = textView.convert(point, to: scrollView)
        return CGPoint(x: converted.x, y: scrollView.isFlipped ? converted.y : scrollView.bounds.height - converted.y)
    }

    func setHover(_ hover: TranscriptHover?, code: TranscriptCodeCopy?) {
        if hover == nil { hoverReach = nil; model.barHovered = false }
        if model.hover != hover { model.hover = hover }
        if model.codeCopy != code { model.codeCopy = code }
    }


    func canRegenerate(_ message: TranscriptMessageReference) -> Bool { message.action?.canRetry == true }

    func isReading(_ message: TranscriptMessageReference) -> Bool {
        guard let id = model.speechOperation else { return false }
        return appModel?.face.slot(.voice(id)).select("speaking", as: VoiceFace.self) {
            $0?.message == message.id && $0?.phase == .speaking
        } == true
    }

    private func holdsWhole(_ id: String) -> Bool { completeDocument || shown.blocks.first?.messageID != id }

    private func messageText(_ id: String, markdown: Bool) -> String? {
        let positions = shown.blocks.indices.filter { shown.blocks[$0].messageID == id }
        return text(for: positions.map { NSRange(location: start($0), length: lengths[$0]) }, markdown: markdown)
    }

    func copyMessage(_ id: String) {
        guard holdsWhole(id) else { withCompleteDocument { [weak self] in self?.copyMessage(id) }; return }
        guard let text = messageText(id, markdown: false) else { showToast("No visible message text to copy."); return }
        showToast(MacClipboard.copy(text) ? "Copied" : MacClipboard.copyFailure)
    }

    func copyMarkdown(_ id: String) {
        guard holdsWhole(id) else { withCompleteDocument { [weak self] in self?.copyMarkdown(id) }; return }
        guard let text = messageText(id, markdown: true) else { showToast("No visible message text to copy."); return }
        showToast(MacClipboard.copy(text) ? "Copied as Markdown" : MacClipboard.copyFailure)
    }

    func copyCode(_ blockID: String) {
        guard let position = index[blockID], case .code(_, let text) = shown.blocks[position].kind else { return }
        if !MacClipboard.copy(text.replacingOccurrences(of: "\u{2028}", with: "\n")) { showToast(MacClipboard.copyFailure) }
    }

    func readAloud(_ id: String) {
        guard let client = appModel?.client else { return }
        let operation = UUID(), session = sessionID
        model.speechOperation = operation
        observeSpeech(operation)
        Task {
            do {
                try TranscriptFaceReply.success(try await client.act(.voice(.speak(
                    id: operation, session: session, message: id, text: ""))))
            } catch { showToast(error.localizedDescription) }
        }
    }

    func stopReading() {
        guard let client = appModel?.client, let operation = model.speechOperation else { return }
        Task {
            do { try TranscriptFaceReply.success(try await client.act(.voice(.stopSpeech(id: operation)))) }
            catch { showToast(error.localizedDescription) }
        }
    }

    private func observeSpeech(_ operation: UUID) {
        guard let appModel else { return }
        let selection = appModel.face.slot(.voice(operation)).selection("state", as: VoiceFace.self) { $0?.state }
        speechChanges?.cancel()
        let changes = Observations { selection.part }
        speechChanges = Task { [weak self] in
            for await state in changes {
                guard !Task.isCancelled, let self, model.speechOperation == operation, model.controller === self else { return }
                if case .unavailable(let failure)? = state { showToast(failure.localizedDescription) }
            }
        }
    }

    func regenerate(_ id: String) {
        model.retryMessage = id
        model.retryRequested = true
    }

    func retry(_ id: String, choice: RetryChoice) {
        guard let client = appModel?.client else { return }
        let session = sessionID
        Task {
            do { try TranscriptFaceReply.success(try await client.act(.regenerate(session: session, message: id, choice: choice))) }
            catch { showToast(error.localizedDescription) }
        }
    }

    func remember(_ id: String) {
        guard holdsWhole(id) else { withCompleteDocument { [weak self] in self?.remember(id) }; return }
        guard let client = appModel?.client, let text = messageText(id, markdown: false) else {
            showToast("No visible message text to remember.")
            return
        }
        Task {
            do {
                let reply = try await client.act(.remember(text: text))
                try TranscriptFaceReply.success(reply)
                guard case .acknowledged = reply else { throw TranscriptFaceReply.unexpected }
                showToast("Remembered")
            } catch { showToast(error.localizedDescription) }
        }
    }

    func revise(_ id: String) {
        guard holdsWhole(id) else { withCompleteDocument { [weak self] in self?.revise(id) }; return }
        guard let text = messageText(id, markdown: true) else { showToast("No visible message text to revise."); return }
        model.revising = TranscriptRevision(session: sessionID, id: id, text: text)
    }

    func sendRevision(_ revision: TranscriptRevision, text: String) async throws {
        guard let appModel else { throw WireFailure(code: "face_unavailable", message: "The app is not connected.", cause: nil, effects: .none) }
        _ = try await appModel.chatAct(.revise(session: revision.session, message: revision.id, from: revision.text, text: text))
    }

    func showData(_ id: String) {
        model.dataMessage = TranscriptMessageReference(session: sessionID, id: id, role: "", action: nil)
    }

    func showToast(_ text: String) { model.show(text) }

    func openExchange(_ exchange: OtherRoomExchange) {
        model.openedContact = exchange.contactID
    }
}
