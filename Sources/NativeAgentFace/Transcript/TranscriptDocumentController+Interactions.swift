import CoreGraphics
import AppKit
import OSLog
import Foundation
import Observation
import NativeAgentShared
// Blueprint: | `TranscriptDocumentController+Interactions.swift` | Reading line and offset across conversation switches, hit testing, hover, reveal and message actions |

extension TranscriptDocumentController {
    private func hit(atViewPoint point: NSPoint) -> (fragment: NSTextLayoutFragment, block: Int)? {
        let origin = textView.textContainerOrigin
        guard let fragment = layout.textLayoutFragment(for: CGPoint(x: point.x - origin.x, y: point.y - origin.y)) else { return nil }
        let character = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        guard let block = block(atCharacter: character), block < shown.blocks.count else { return nil }
        return (fragment, block)
    }

    func block(atViewPoint point: NSPoint) -> Int? { hit(atViewPoint: point)?.block }

    private func actionable(_ block: TranscriptBlock) -> TranscriptMessageReference? {
        guard block.allowsMessageActions else { return nil }
        guard ["user", "assistant", "system"].contains(block.role) else { return nil }
        return TranscriptMessageReference(session: sessionID, id: block.messageID, role: block.role)
    }

    func menuTarget(atViewPoint point: NSPoint) -> TranscriptMenuTarget? {
        guard let hit = hit(atViewPoint: point) else { return nil }
        let block = shown.blocks[hit.block]
        var code: String?
        if case .code = block.kind { code = block.id }
        return TranscriptMenuTarget(message: actionable(block), codeBlockID: code, thing: hand == nil ? nil : thing(hit.block))
    }

    func toggleFold(atViewPoint point: NSPoint) -> Bool {
        guard let hit = hit(atViewPoint: point), hit.fragment is TranscriptFoldFragment else { return false }
        let group = shown.blocks[hit.block].messageID
        setFold(group, open: !folds.openFolds.contains(group))
        return true
    }


    func block(of asked: TranscriptReveal) -> String? { asked.spot?.block ?? asked.held.flatMap { standing(for: $0) } }

    func reveal(_ asked: TranscriptReveal) {
        guard asked.session == sessionID else { return }
        var asked = asked
        if asked.readAnswer {
            guard holdsConversation else { pendingReveal = nil; return }
            if let turn = asked.answerTurn, let said = held?.notice?.said, said.id == turn { asked.message = said.message }
            guard isActive, isDrawn else { pendingReveal = asked; return }
        }
        pendingPlace = nil
        guard !pendingOpen, holdsWhole(asked.message) else {
            pendingReveal = asked
            reachHistory()
            return
        }
        pendingReveal = nil
        let sought = self.block(of: asked)
        guard sought.map({ holdBlock($0) }) ?? holdMessage(asked.message, saying: asked.passage) else {
            if knowsMessage(asked.message) {
                showToast("That message couldn’t be shown.")
                handle?.above.stay()
            } else {
                pendingReveal = asked
                reachHistory()
            }
            return
        }
        if asked.readAnswer { return readAnswer(asked) }
        guard let position = sought.map({ index[$0] }) ?? shown.blocks.firstIndex(where: { block in
            if case .hand = block.kind { return false }
            return block.messageID == asked.message
        }) else {
            handle?.above.stay()
            return
        }
        let spoken = asked.passage.flatMap(FindWords.init).flatMap { said(asked.message, $0) }
        let landing = asked.spot.flatMap { self.landing(on: $0, at: position) }
            ?? asked.held.flatMap { self.landing(on: $0, at: position) }
            ?? spoken ?? FindLanding(range: NSRange(location: start(position), length: lengths[position]), depth: 0.5, passage: "")
        guard let block = block(atCharacter: landing.range.location) else { return }
        if let group = shown.blocks[block].foldGroup, !folds.openFolds.contains(group) { setFold(group, open: true) }
        guard let location = location(at: landing.range.location) else { pendingReveal = asked; return }
        layout.ensureLayout(for: NSTextRange(location: location))
        guard let frame = layout.textLayoutFragment(for: location)?.layoutFragmentFrame else { pendingReveal = asked; return }
        if let depth = asked.depth {
            readerMove { shiftScroll(by: frame.minY + textView.textContainerOrigin.y - readingTop - depth) }
            handle?.above.opened()
            return
        }
        handle?.above.land()
        var middle = frame.minY + frame.height * landing.depth
        if case .attachment = shown.blocks[block].kind {
            finding.corrects = asked.spot
            if let landed = finding.landed, landed.spot == asked.spot { middle = frame.minY + landed.frame.midY }
        } else if let line = rects(of: landing.range).first { middle = line.midY }
        middle += textView.textContainerOrigin.y
        let there = shown.blocks[block]
        if let spot = asked.spot {
            findMove(middle)
            handle?.find.landed(on: spot, saying: landing.passage)
        } else {
            readerMove { center(middle) }
            if let held = asked.held { seekRow(of: held, in: there) }
            if textView.window != nil { textView.showFindIndicator(for: landing.range) }
        }
    }

    private func said(_ message: String, _ words: FindWords) -> FindLanding? {
        for position in shown.blocks.indices where shown.blocks[position].messageID == message {
            let block = NSRange(location: start(position), length: lengths[position])
            if let found = words.first(in: (storage.string as NSString).substring(with: block)) {
                return FindLanding(range: NSRange(location: block.location + found.location, length: found.length), depth: 0.5, passage: "")
            }
        }
        return nil
    }

    func restorePlace() {
        guard let place = pendingPlace, !pendingOpen else { return }
        let arrived = isDrawnWhole && held?.seeks(place.openingMessageID) != true
        guard let stand = block(standingFor: place.line.id) ?? (arrived ? firstVisible(of: place.message) : nil) else {
            if arrived { leavePlace() }
            return
        }
        guard !hiddenLive.contains(stand.id) else { return }
        guard holdBlock(stand.id), let position = index[stand.id], let location = location(at: start(position)) else {
            if arrived { pendingPlace = nil }
            return
        }
        layout.ensureLayout(for: NSTextRange(location: location))
        guard restore(place.line, at: position) else { return }
        following = false
        moving { layout.textViewportLayoutController.layoutViewport() }
        guard !historyHeightOwed, arrived else { return }
        pendingPlace = nil
        following = reachesEnd ?? false
        positionLog.debug("restored block=\(position) top=\(self.readingTop) height=\(self.textView.frame.height) following=\(self.following)")
        if following { landAtEnd() }
        didMove()
    }

    private func firstVisible(of message: String) -> TranscriptBlock? {
        knownBlocks(ofMessage: message).first { block in block.foldGroup.map { folds.openFolds.contains($0) } != false }
    }

    private func leavePlace() {
        pendingPlace = nil
        handle?.places[sessionID] = nil
        following = reachesEnd ?? false
        didMove()
    }

    func topPlace() -> TranscriptPlace? {
        guard let line = recordPlace() else { return nil }
        let message = shown.blocks[line.block].messageID
        let first = shown.blocks[...line.block].last { $0.role == "user" || $0.role == "assistant" }
        return TranscriptPlace(message: message, line: line, openingMessageID: first?.messageID ?? message)
    }

    func revealMissing() {
        if let asked = pendingReveal, asked.readAnswer { Aloud.answers.dismiss(asked.message, in: sessionID) }
        pendingReveal = nil
        handle?.above.stay()
        showToast("That message is no longer in this conversation.")
    }

    func revealIfAsked() {
        guard let asked = pendingReveal else { return }
        if let turn = asked.answerTurn, let said = held?.notice?.said, turn == said.id, said.message != asked.message {
            reveal(asked)
        } else if !pendingOpen, knowsMessage(asked.message) { reveal(asked) } else { reachHistory() }
    }

    func standAtNewest(on message: String?) {
        pendingPlace = nil
        seeksUnread = false
        following = true
        goToLatest()
        answer = message
        guard message != nil, !pendingOpen else { return }
        landAtEnd()
        didMove()
    }

    func goToLatest() {
        guard !pendingOpen, reaches(holdLatest(), or: "The newest message couldn’t be shown") else { return }
        following = true
        answer = nil
        readerMove { landAtEnd() }
        handle?.above.land()
    }

    func reaches(_ held: Bool, or failure: String) -> Bool {
        if held { return true }
        showToast(failure + ".")
        return false
    }

    func endConversation(startingWith session: String) {
        speechChanges?.cancel()
        speechChanges = nil
        model.take(session)
    }

    func withCompleteDocument(_ action: @escaping @MainActor () -> Void) {
        if completeDocument { action(); return }
        completeActions.append(action)
        model.waitingForCompleteDocument = true
        reachAll()
    }

    func withStart(_ action: @escaping @MainActor () -> Void) {
        if isDrawnWhole, !missesStart { action(); return }
        startActions.append(action)
        model.waitingForCompleteDocument = true
        held?.reach(.row(0))
    }

    var hasPendingDocumentCommand: Bool { !completeActions.isEmpty }
    var asksForMore: Bool { hasPendingDocumentCommand || !startActions.isEmpty || unreadRow != nil }
    var asksForHistory: Bool { asksForMore || pendingReveal != nil }

    func cancelHistoryCommands() {
        openingActions.removeAll()
        startActions.removeAll()
        completeActions.removeAll()
        pendingReveal = nil
        unreadRow = nil
        handle?.above.stay()
        model.waitingForCompleteDocument = false
    }

    func hover(atViewPoint point: NSPoint?) {
        guard !model.barHovered else { return }
        let point = handle?.above.isOpen == true ? nil : point
        let open = point.flatMap { hint(atViewPoint: $0) }
        if model.openWords != open { model.openWords = open }
        if let point, let reach = hoverReach, model.hover != nil, reach.contains(point.y), !meetsTurnLine(reach) { return }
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
            let half = NativeAgentShellLayout.controlHeight / 2
            if !meetsTurnLine((y - half)...(y + half)) {
                code = TranscriptCodeCopy(blockID: block.id, anchor: hostPoint(NSPoint(x: x, y: y)))
            }
        }
        guard let message = actionable(block) else {
            setHover(nil, code: code)
            return
        }
        var last = hit.block
        while last + 1 < shown.blocks.count, shown.blocks[last + 1].messageID == message.id { last += 1 }
        while last > hit.block, let group = shown.blocks[last].foldGroup, !folds.openFolds.contains(group) { last -= 1 }
        guard let frame = blockFrame(last) else {
            setHover(nil, code: code)
            return
        }
        if last + 1 < shown.blocks.count, case .attachment = shown.blocks[last + 1].kind {
            setHover(nil, code: code)
            return
        }
        let seatsRight: Bool
        if case .user = shown.blocks[hit.block].kind { seatsRight = !TranscriptDirection.rightToLeft }
        else { seatsRight = TranscriptDirection.rightToLeft }
        let bottom = frame.maxY + origin.y
        guard !meetsTurnLine(bottom...(bottom + NativeAgentShellLayout.hoverBarStrip)) else {
            setHover(nil, code: code)
            return
        }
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

    func hostPoint(_ point: NSPoint) -> CGPoint {
        let converted = textView.convert(point, to: scrollView)
        return CGPoint(x: converted.x, y: scrollView.isFlipped ? converted.y : scrollView.bounds.height - converted.y)
    }

    func setHover(_ hover: TranscriptHover?, code: TranscriptCodeCopy?) {
        if hover == nil { hoverReach = nil; model.barHovered = false }
        if model.hover != hover { model.hover = hover }
        if model.codeCopy != code { model.codeCopy = code }
    }


    func canRegenerate(_ message: TranscriptMessageReference) -> Bool { data.retries.contains(message.id) }

    func isReading(_ message: TranscriptMessageReference) -> Bool {
        model.speechStarting == message.id || speechOperations(message.id).contains { operation in
            appModel?.face.slot(.voice(operation)).select("speaking", as: VoiceFace.self) {
                $0?.message == message.id && $0?.phase == .speaking
            } == true
        }
    }

    private var spokenReply: String? {
        for operation in [model.speechOperation, held?.rows.last.flatMap { UUID(uuidString: $0.id) }].compactMap(\.self) {
            if let message = appModel?.face.slot(.voice(operation)).select("spoken", as: VoiceFace.self, {
                $0?.phase == .speaking ? $0?.message : nil
            }) { return message }
        }
        return nil
    }

    private func speechOperations(_ message: String) -> [UUID] {
        [UUID(uuidString: message), model.speechOperation].compactMap(\.self)
    }

    func stepThings(_ message: String) async throws -> [FaceResolvedAttachment] {
        try await things(.readStepThings(session: sessionID, message: message))
    }

    func things(_ act: FaceAct) async throws -> [FaceResolvedAttachment] {
        guard let client = appModel?.client else {
            throw PartCallError(code: "window_connecting", message: "This window is still connecting. Try again in a moment.")
        }
        switch try await client.act(act) {
        case .attachments(let things): return things
        case .failed(let failure), .refused(let failure): throw failure
        default: throw TranscriptFaceReply.unexpected
        }
    }

    func holdsWhole(_ id: String) -> Bool { completeDocument || pageRows != nil || oldestKnown?.messageID != id }

    private func messageText(_ id: String, markdown: Bool, to use: String) -> String? {
        guard reaches(holdWholeMessage(id), or: "The whole message couldn’t be drawn, so there is nothing to " + use)
        else { return nil }
        let positions = shown.blocks.indices.filter { shown.blocks[$0].messageID == id }
        if let text = text(for: positions.map { NSRange(location: start($0), length: lengths[$0]) }, markdown: markdown) { return text }
        showToast("No visible message text to " + use + ".")
        return nil
    }

    func copyMessage(_ id: String) {
        guard holdsWhole(id) else { openingActions.append { [weak self] in self?.copyMessage(id) }; return }
        guard let text = messageText(id, markdown: false, to: "copy") else { return }
        showToast(MacClipboard.copy(text) ? "Copied" : MacClipboard.copyFailure)
    }

    func copyMarkdown(_ id: String) {
        guard holdsWhole(id) else { openingActions.append { [weak self] in self?.copyMarkdown(id) }; return }
        guard let text = messageText(id, markdown: true, to: "copy") else { return }
        showToast(MacClipboard.copy(text) ? "Copied as Markdown" : MacClipboard.copyFailure)
    }

    func copyCode(_ blockID: String) {
        guard let position = index[blockID], case .code(_, let text) = shown.blocks[position].kind else { return }
        showToast(MacClipboard.copy(text.replacingOccurrences(of: "\u{2028}", with: "\n")) ? "Copied" : MacClipboard.copyFailure)
    }

    func codeCopyActions() -> [NSAccessibilityCustomAction] {
        let codes = shown.blocks[viewportPositions].filter { block in
            if case .code = block.kind { return true }
            return false
        }
        return codes.enumerated().map { place, block in
            NSAccessibilityCustomAction(name: codes.count == 1 ? "Copy code" : "Copy code \(place + 1) of \(codes.count)") { [weak self] in
                self?.copyCode(block.id)
                return self != nil
            }
        }
    }

    func replyReadingActions() -> [NSAccessibilityCustomAction] {
        let session = sessionID
        guard isActive, let held else { return [] }
        var targets = readingActions(above: readingBottom) { id in
            id != held.live?.id && held.rows.last(where: { $0.id == id })?.content.trimmedNonEmpty != nil
        }
        if let spoken = model.speechStarting ?? spokenReply, !targets.contains(where: { $0.id == spoken }) { targets.append((spoken, "Stop reading")) }
        return targets.map { id, name in
            let message = TranscriptMessageReference(session: session, id: id, role: "assistant")
            let reading = isReading(message)
            return NSAccessibilityCustomAction(name: reading ? "Stop reading" : name) { [weak self] in
                guard let self, sessionID == session, isActive, isReading(message) == reading else { return false }
                if reading { stopReading(id) } else { readAloud(id) }
                return true
            }
        }
    }

    func readAloud(_ id: String) {
        guard let client = appModel?.client else { return }
        let operation = UUID(uuidString: id) ?? UUID(), session = sessionID
        model.speechOperation = operation
        model.speechStarting = id
        observeSpeech(operation)
        Task {
            defer { if model.speechStarting == id { model.speechStarting = nil } }
            do {
                try TranscriptFaceReply.success(try await client.act(.voice(.speak(
                    id: operation, session: session, message: id, text: ""))))
            } catch { showToast(error.localizedDescription, from: session) }
        }
    }

    func stopReading(_ id: String) {
        guard let client = appModel?.client, let operation = speechOperations(id).first else { return }
        let session = sessionID
        model.speechStarting = nil
        Task {
            do { try TranscriptFaceReply.success(try await client.act(.voice(.stopSpeech(id: operation)))) }
            catch { showToast(error.localizedDescription, from: session) }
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
            catch { showToast(error.localizedDescription, from: session) }
        }
    }

    func remember(_ id: String) {
        guard holdsWhole(id) else { openingActions.append { [weak self] in self?.remember(id) }; return }
        guard let client = appModel?.client, let text = messageText(id, markdown: false, to: "remember") else { return }
        let session = sessionID
        Task {
            do {
                let reply = try await client.act(.remember(text: text))
                try TranscriptFaceReply.success(reply)
                guard case .acknowledged = reply else { throw TranscriptFaceReply.unexpected }
                showToast("Remembered", from: session)
            } catch { showToast(error.localizedDescription, from: session) }
        }
    }

    func revise(_ id: String) {
        guard holdsWhole(id) else { openingActions.append { [weak self] in self?.revise(id) }; return }
        guard let text = messageText(id, markdown: true, to: "revise") else { return }
        model.revising = TranscriptRevision(session: sessionID, id: id, text: text)
    }

    func sendRevision(_ revision: TranscriptRevision, text: String) async throws {
        guard let appModel else { throw WireFailure(code: "face_unavailable", message: "The app is not connected.", cause: nil, effects: .none) }
        let held = appModel.hands[revision.session].reserve()
        _ = try await appModel.checkedFaceAct(.revise(session: revision.session, message: revision.id, from: revision.text, text: text, inHand: held?.thing))
        held?.went()
    }

    func showData(_ id: String) {
        model.dataMessage = TranscriptMessageReference(session: sessionID, id: id, role: "")
    }

    func showToast(_ text: String, from session: String? = nil) { model.toasts.show(text, from: session ?? sessionID) }
}
