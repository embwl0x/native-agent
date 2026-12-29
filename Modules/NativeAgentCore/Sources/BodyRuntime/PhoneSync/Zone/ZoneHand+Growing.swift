import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `ZoneHand+Growing.swift` | An answer as it is written: one record, named from its first word as the row it is saved as, that grows while a phone is looking, the words and the things shown among them with their files, each save after the last and no rest before the first word or words committed before work |

extension ZoneHand {
    func growingAttachments(_ message: String, in session: String) -> [PersistedAttachment]? {
        let answers = live.values.filter { !$0.hasEnded && $0.session == session && $0.id == message }
        guard !answers.isEmpty else { return nil }
        return answers.count == 1 ? answers[0].shown : []
    }

    func beginAnswer(to message: BridgeMessage, in session: String) {
        guard live[message.id] == nil, message.metadata?["suppressUserAppend"] != "true" else { return }
        live[message.id] = LiveAnswer(session: session, id: ZoneName.answer(to: message.id).uuidString, run: message.id, source: "ios")
        showGrowing()
    }

    func grow(_ event: ChatLiveTap.Event) {
        let run = event.runId
        guard isRunning, !ended.contains(run), live[run]?.hasEnded != true else { return }
        func start() -> LiveAnswer {
            LiveAnswer(session: event.sessionId, id: NativeAgentEngine.phoneMessageID(event.answer), run: run, source: event.surface)
        }
        var answer: LiveAnswer
        switch event.kind {
        case .delta(let text):
            guard !text.isEmpty else { return }
            if live[run, default: start()].append(text) { growingRest?.cancel() }
            return showGrowing()
        case .progress(.shown(let things)):
            answer = live[run] ?? start()
            answer.shown = things.map { thing in
                var shown = PersistedAttachment(thing)
                shown.shape = shown.shape?.onPhone
                return shown
            }
            answer.isReady = false
            answer.isOwed = true
        case .progress(.proseKept(let kept)):
            answer = live[run] ?? start()
            guard !answer.text.isEmpty, answer.source == "ios" || sync.phonesLooking.isAny else { return }
            let stream = TurnSecretRedactor.redactText(answer.text)
            guard stream.utf8.count <= ZoneThing.contentLimit / 2 else { return }
            let mark = SpokenBoundary(stream: stream, kept: TurnSecretRedactor.redactText(kept))
            guard mark != answer.kept else { return }
            answer.kept = mark
            answer.isOwed = true
            answer.urgent = true
            growingRest?.cancel()
        case .progress(let progress):
            answer = live[run] ?? start()
            guard answer.presence.receive(progress) else { live[run] = answer; return }
            answer.isOwed = true
        case .answered, .incomplete, .failed, .cancelled:
            answer = live[run] ?? start()
            answer.hasEnded = true
            answer.times.finished = Date()
        }
        live[run] = answer
        if answer.hasEnded { changed(session: answer.session) } else { showGrowing() }
    }

    func showGrowing() {
        guard growingSave == nil, sync.phonesLooking.isAny, live.values.contains(where: { $0.isOwed && !$0.hasEnded && !$0.preparing }) else { return }
        growingSave = Task { await saveGrowing() }
    }

    private func saveGrowing() async {
        defer { growingSave = nil }
        while isRunning, sync.phonesLooking.isAny, let road {
            let pending = live.values.filter { $0.isOwed && !$0.hasEnded }
            for answer in pending where !answer.isReady && !answer.preparing {
                live[answer.run]?.preparing = true
                Task { await readShown(answer) }
            }
            let owed = pending.filter(\.isReady)
            guard !owed.isEmpty else { return }
            var asked: TimeInterval?
            var things: [ZoneThing] = [], leaving: [String] = [], prepared: [LiveAnswer] = [], failed: [LiveAnswer] = []
            var first: Set<String> = []
            for answer in owed {
                live[answer.run]?.isOwed = false
                live[answer.run]?.urgent = false
                do {
                    let (thing, prose) = try growing(answer, road)
                    leaving += try vacated(answer.files, of: answer.name, road)
                    things.append(thing)
                    prepared.append(answer)
                    if prose && !answer.sentProse { first.insert(answer.run) }
                } catch {
                    failed.append(answer)
                    nativeLog("[iCloudBridge] a growing answer could not be written: %@", error.localizedDescription)
                }
            }
            let rings = prepared.contains { answer in
                guard answer.source == "ios", first.contains(answer.run),
                      let device = arrivals.first(where: { $0.id == answer.run })?.device else { return false }
                return sync.phonesLooking.isShowing(answer.session, on: device)
            }
            let batch = Task { [things, leaving] in
                _ = try await road.transport.saveZone(things, removing: leaving, in: road.zone, rings: rings)
            }
            growingBatch = (Set(things.map(\.name)), batch)
            do {
                try await batch.value
                guard self.road === road else { growingBatch = nil; continue }
                for run in first { live[run]?.sentProse = true }
                if !leaving.isEmpty {
                    try road.store.noteLaid([], removed: leaving, in: nil)
                    wake("files")
                }
                for answer in prepared { try oweFiles(answer, road) }
            } catch {
                failed += prepared
                asked = DeviceSyncError.retryAfter(error)
                nativeLog("[iCloudBridge] a growing answer was not saved: %@", error.localizedDescription)
            }
            growingBatch = nil
            guard self.road === road else { continue }
            for answer in failed { live[answer.run]?.isOwed = true }
            if failed.isEmpty { await restGrowing() }
            else { do { try await Task.sleep(for: .seconds(asked ?? 5)) } catch { return } }
        }
    }

    private func restGrowing() async {
        guard !live.values.contains(where: { $0.urgent && !$0.hasEnded }) else { return }
        let rest = Task { do { try await Task.sleep(for: .seconds(0.7)) } catch {} }
        growingRest = rest
        await rest.value
        growingRest = nil
    }

    private func readShown(_ answer: LiveAnswer) async {
        let manifest = await Self.manifest(answer.files, answer.shown, keeping: nil, of: answer.name, in: wholeWords, live: answer.uploads)
        for (operation, error) in manifest.failures { await note(operation, error) }
        live[answer.run]?.preparing = false
        defer { showGrowing() }
        guard let now = live[answer.run], !now.hasEnded, now.shown == answer.shown else { return }
        live[answer.run]?.shown = manifest.shown
        live[answer.run]?.files = manifest.files
        live[answer.run]?.uploads = manifest.uploads
        live[answer.run]?.isReady = true
    }

    private func oweFiles(_ answer: LiveAnswer, _ road: Road) throws {
        for (index, upload) in answer.uploads {
            let name = ZoneName.file(index, of: answer.name)
            if try road.store.laid(name) == nil { try oweMissing(name, at: upload.path, road) }
        }
        let isWhole = answer.shown.allSatisfy { shown in
            shown.path == nil || answer.files?.contains { $0.attachment == shown.id } == true
        }
        if !isWhole { live[answer.run]?.isReady = false }
    }

    private func growing(_ answer: LiveAnswer, _ road: Road) throws -> (ZoneThing, Bool) {
        let known = answer.place == nil || answer.files != nil ? try road.store.laid(answer.name)?.laid : nil
        let place = try answer.place ?? known?.ordinal ?? road.store.lastPlace(in: answer.session) + 1
        if answer.place == nil || known?.extra?.files != answer.files {
            live[answer.run]?.place = place
            var extra = known?.extra
            if let files = answer.files {
                if extra == nil { extra = ZoneMessage() }
                extra?.files = files
            }
            try road.store.noteLaid([.init(name: answer.name, digest: ZoneStore.Laid.growing, ordinal: place, extra: extra)], in: answer.session)
        }
        var metadata: ChatMessageMetadata?
        if !answer.shown.isEmpty {
            metadata = ChatMessageMetadata()
            metadata?.attachments = answer.shown
        }
        let row = try PhoneRow.growing(ChatMessageRecord(id: answer.id,
            sessionId: answer.session, role: "assistant", content: TurnSecretRedactor.redactText(answer.text),
            createdAt: NativeTimestampFormat.plainZulu(answer.times.firstWord ?? Date()), runId: answer.run, source: answer.source, metadata: metadata))
        let body = ZoneMessage(row: row, place: place, growing: .init(line: answer.presence.line.map(TurnSecretRedactor.redactText), kept: answer.kept,
                                                                 invocation: answer.presence.invocation),
                               files: answer.files, times: answer.times)
        let thing = try ZoneThing(name: answer.name, kind: .message, pen: .agent, session: answer.session, body).sealed(with: road.secret)
        return (thing, row.content.contains { !$0.isWhitespace })
    }

    func settleGrowing(_ names: Set<String>) async {
        for answer in live.values where names.contains(answer.name) { live[answer.run]?.hasEnded = true }
        if let growingBatch, !growingBatch.names.isDisjoint(with: names) { _ = try? await growingBatch.save.value }
    }

    func forgetEnded(in session: String, named names: Set<String>) {
        for answer in live.values where answer.session == session && answer.hasEnded && names.contains(answer.name) {
            live[answer.run] = nil
            ended.insert(answer.run)
        }
        if ended.count > 400 { ended.removeAll() }
        if session == order.first { wake("newest") }
    }
}
