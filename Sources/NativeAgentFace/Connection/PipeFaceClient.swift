import AppKit
import Foundation
import NativeAgentShared
import Observation
import Synchronization
// Blueprint: | `PipeFaceClient.swift` | Renderer act correlation, an act made before the pipe is open sent once it is, frame application and body-call dispatch over the inherited pipes; the body's last word (`leaving`) and its end, after which what it last said stays drawn, every act in flight ends with its effects as they are known and a new one is answered at once that the body is away |

@MainActor
@Observable
final class PipeFaceClient: FaceClient {
    enum State: Equatable { case connecting, connected, failed(String), closed }

    let face = FaceFeed()
    private(set) var state = State.connecting
    var isConnected: Bool { !ended && state == .connected }
    private(set) var bodyLeft = false
    @ObservationIgnored private var leaving: BodyLeaving?
    private var afterConnect: [() -> Void] = []
    func whenConnected(_ work: @escaping () -> Void) {
        if isConnected { work() } else if !ended { afterConnect.append(work) }
    }
    @ObservationIgnored private let displayFrame = DisplayFrame()
    @ObservationIgnored private var link: FaceLink.Connection?
    @ObservationIgnored private weak var router: FaceCallRouter?
    @ObservationIgnored private var ended = false
    @ObservationIgnored private var waiting: [UInt64: (act: PendingAct, reply: CheckedContinuation<FaceActReply, Error>)] = [:]
    @ObservationIgnored private var abandoned: Set<UInt64> = []
    @ObservationIgnored private var receipts: [UInt64: FaceAct] = [:]
    @ObservationIgnored var onReceiptFailure: ((WireFailure) -> Void)?
    @ObservationIgnored private var calls: [UInt64: Task<Void, Never>] = [:]
    private var epoch: UUID?
    @ObservationIgnored private var linkWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var appliedBarriers: Set<UUID> = []
    @ObservationIgnored private var batches: [FaceBatch] = []
    @ObservationIgnored private var frameTask: Task<Void, Never>?
    @ObservationIgnored private var log: FaceLinkLog?
    @ObservationIgnored private var requestNames: [UInt64: String] = [:]

    @ObservationIgnored private var requests = FaceLink.Requests()
    @ObservationIgnored private var lastCall: UInt64 = 0

    private final class PendingAct: Sendable {
        @MainActor var id: UInt64?
        private let pending = Atomic(true)

        nonisolated func claim() -> Bool {
            pending.exchange(false, ordering: .relaxed)
        }
    }

    private func enqueue(_ act: FaceAct, link: FaceLink.Connection, beginWrite: (@Sendable () -> Bool)? = nil) throws -> (id: UInt64, write: Task<Void, Error>) {
        let request = try requests.enqueue(on: link, beginWrite: beginWrite) { .act(id: $0, act) }
        let name = FaceLinkLog.act(act)
        requestNames[request.id] = name
        log?.record("queued request=\(request.id) act=\(name)")
        return request
    }

    private func receipt(_ act: FaceAct, link: FaceLink.Connection) async throws {
        let request = try enqueue(act, link: link)
        receipts[request.id] = act
        try await request.write.value
    }

    var connectionID: UUID? { epoch }

    func openLinkRecord() async throws {
        guard log == nil, !ended else { throw FaceWireError.invalidFeedOrder }
        guard let path = ProcessInfo.processInfo.environment["NATIVEAGENT_FACE_DATA_ROOT"], !path.isEmpty else {
            throw WireFailure(code: "face_data_root_missing", message: "I did not supply this window's diagnostics root.",
                              cause: nil, effects: .none)
        }
        let record = try await FaceLinkLog.open(dataRoot: URL(fileURLWithPath: path, isDirectory: true), role: .face) { [weak self] error in
            await self?.recordFailed(error)
        }
        log = record
        FaceHitches.shared.attach(record)
    }

    private func recordFailed(_ error: any Error) {
        onReceiptFailure?(WireFailure(code: "face_log_write_failed", message: "This window could not append its link record.",
            cause: TurnSecretRedactor.redactText(error.localizedDescription), effects: .none))
    }

    func connectionFailed(_ error: any Error) async { await end(error) }

    func act(_ act: FaceAct) async throws -> FaceActReply {
        switch act {
        case .voice(.finishDictation), .beginOAuth: return try await protectedAct(act)
        default: return try await self.act(act, retainingReply: false)
        }
    }

    func protectedAct(_ act: FaceAct) async throws -> FaceActReply {
        try await self.act(act, retainingReply: true)
    }

    private func linked() async {
        guard link == nil, !ended else { return }
        await withCheckedContinuation { linkWaiters.append($0) }
    }

    private func linkSettled() {
        let waiters = linkWaiters
        linkWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private static let away = WireFailure(code: "face_body_away", message: "I'm not running just now, so I can't do that yet.", cause: nil, effects: .none)

    private func act(_ act: FaceAct, retainingReply: Bool) async throws -> FaceActReply {
        await linked()
        if bodyLeft {
            if case .unobserve = act { return .acknowledged }
            throw Self.away
        }
        if FaceLinkLog.during == nil { FaceLinkLog.during = .act(FaceLinkLog.act(act)) }
        let pending = PendingAct()
        return try await withTaskCancellationHandler {
            return try await withCheckedThrowingContinuation { continuation in
                let id: UInt64, write: Task<Void, Error>
                do {
                    try Task.checkCancellation()
                    guard !ended, let link else { throw FaceWireError.disconnected }
                    (id, write) = try enqueue(act, link: link, beginWrite: pending.claim)
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                pending.id = id
                waiting[id] = (pending, continuation)
                Task {
                    do { try await write.value }
                    catch { await broke(error) }
                }
            }
        } onCancel: {
            let withdrawn = pending.claim()
            Task { @MainActor in
                guard let id = pending.id, self.waiting[id] != nil else { return }
                if withdrawn {
                    self.requestNames.removeValue(forKey: id)
                    self.log?.record("withdrawn request=\(id)")
                    self.waiting.removeValue(forKey: id)?.reply.resume(throwing: WireFailure(code: "face_act_cancelled",
                        message: "Cancelled before sending the request.", cause: "Request \(id).", effects: .none))
                    return
                }
                if !retainingReply, let continuation = self.waiting.removeValue(forKey: id)?.reply {
                    self.abandoned.insert(id)
                    continuation.resume(throwing: WireFailure(code: "face_act_cancelled", message: "Stopped waiting for my reply.",
                        cause: "Request \(id); its effects are unknown. Reconcile before repeating it.", effects: .unknown))
                }
                guard !self.ended, let link = self.link else { return }
                do { try await self.receipt(.cancelRequest(id), link: link) }
                catch { await self.broke(error) }
            }
        }
    }

    func requireApplied(_ request: PageRenderRequest) throws {
        guard request.epoch == epoch, appliedBarriers.contains(request.barrier) else { throw FaceWireError.invalidFeedOrder }
    }

    func run(link: FaceLink.Connection, router: FaceCallRouter) async {
        guard self.link == nil, state == .connecting else { return }
        self.link = link
        self.router = router
        linkSettled()
        var incoming = link.incoming.makeAsyncIterator()
        do {
            do { try await receipt(.attach(protocolVersion: FaceEnvelope.protocolVersion), link: link) }
            catch { await broke(error) }
            while let envelope = try await incoming.next() {
                if !Self.outlasts(envelope), await link.reachedEOF { continue }
                switch envelope {
                case .feed(let batch):
                    log?.record { FaceLinkLog.feed(batch) }
                    batches.append(batch)
                    if frameTask == nil { frameTask = Task { await draw(link: link) } }
                case .actReply(let id, let reply):
                    let name = requestNames.removeValue(forKey: id) ?? "unknown"
                    log?.record("reply request=\(id) act=\(name) result=\(FaceLinkLog.reply(reply))")
                    if let act = waiting.removeValue(forKey: id) { act.reply.resume(returning: reply) }
                    else if abandoned.remove(id) != nil { continue }
                    else if let receipt = receipts.removeValue(forKey: id) {
                        switch reply {
                        case .acknowledged:
                            if case .attach = receipt {
                                state = .connected
                                let work = afterConnect
                                afterConnect = []
                                work.forEach { $0() }
                            }
                        case .failed(let failure), .refused(let failure):
                            if case .attach = receipt { state = .failed(failure.localizedDescription) }
                            else { onReceiptFailure?(failure) }
                        default: throw FaceWireError.invalidFeedOrder
                        }
                    } else { throw FaceWireError.invalidFeedOrder }
                case .call(let id, .leaving(let word)):
                    log?.record("call request=\(id) name=leaving kind=\(word.rawValue)")
                    guard id > lastCall else { throw FaceWireError.invalidFeedOrder }
                    lastCall = id
                    leaving = word
                    bodyLeft = true
                    if word == .quit { FaceAppDelegate.go() }
                case .call(let id, .cancelCall(let target)):
                    log?.record("call request=\(id) name=cancelCall target=\(target)")
                    guard id > lastCall else { throw FaceWireError.invalidFeedOrder }
                    lastCall = id
                    calls[target]?.cancel()
                    do {
                        try await link.send(.reply(id: id, .acknowledged))
                        log?.record("replied request=\(id) result=acknowledged")
                    } catch { await broke(error) }
                case .call(let id, let call):
                    log?.record("call request=\(id) name=\(FaceLinkLog.name(call))")
                    guard id > lastCall else { throw FaceWireError.invalidFeedOrder }
                    lastCall = id
                    calls[id] = Task {
                        guard !ended, !(await link.reachedEOF) else { calls.removeValue(forKey: id); return }
                        let reply = await router.reply(to: call)
                        guard !ended, !(await link.reachedEOF) else { calls.removeValue(forKey: id); return }
                        do {
                            try await link.send(.reply(id: id, reply))
                            log?.record("replied request=\(id) result=\(FaceLinkLog.reply(reply))")
                        } catch {
                            if !Task.isCancelled { await broke(error) }
                        }
                        calls.removeValue(forKey: id)
                    }
                case .act, .reply: throw FaceWireError.invalidFeedOrder
                }
            }
            await end(FaceWireError.disconnected, bodyGone: true)
        } catch { await end(error) }
    }

    private static func outlasts(_ envelope: FaceEnvelope) -> Bool {
        switch envelope {
        case .feed, .actReply, .call(_, .leaving): true
        default: false
        }
    }

    private func broke(_ error: any Error) async {
        if !Self.bodyIsGone(error) { await end(error) }
    }

    private func draw(link: FaceLink.Connection) async {
        defer { frameTask = nil }
        do {
            while !batches.isEmpty {
                await displayFrame.next()
                guard !ended, !(await link.reachedEOF) else { return }
                try Task.checkCancellation()
                let frame = batches
                batches.removeAll()
                if FaceLinkLog.during == nil {
                    let pages = frame.flatMap { batch in
                        batch.values.compactMap { key, value -> (now: PartFaceSnapshot, was: PartFaceSnapshot?)? in
                            guard case .page = key, let next = value.base as? PartFaceSnapshot else { return nil }
                            return (next, face.slot(key).value(as: PartFaceSnapshot.self))
                        }
                    }
                    FaceLinkLog.during = .feed(frame.flatMap { Array($0.values.keys) + $0.removals }, pages: pages)
                }
                try face.applyRemoteFrame(frame)
                for batch in frame {
                    guard let epoch = batch.epoch else { throw FaceWireError.invalidFeedOrder }
                    if batch.replacesAll { self.epoch = epoch; appliedBarriers.removeAll() }
                    appliedBarriers.formUnion(batch.barriers)
                }
                let barriers = frame.flatMap(\.barriers)
                guard !barriers.isEmpty else { continue }
                guard let last = frame.last, let epoch = last.epoch else { throw FaceWireError.invalidFeedOrder }
                try await receipt(.frameApplied(epoch: epoch, sequence: last.sequence, barriers: barriers), link: link)
            }
        } catch { await broke(error) }
    }

    private func end(_ error: any Error, bodyGone: Bool = false) async {
        guard !ended else { return }
        let eof = await link?.reachedEOF == true
        guard !ended else { return }
        ended = true
        let finished = state == .connected
        let bodyGone = bodyGone || eof || bodyLeft || Self.bodyIsGone(error)
        if bodyGone { bodyLeft = true }
        linkSettled()
        var detail = error.localizedDescription
        if let log {
            do {
                let event = eof ? "EOF" : (bodyGone ? "closed " : "error ") + TurnSecretRedactor.redactText(detail)
                try await log.close(finalLine: event)
            } catch { detail += "\nLink record: " + error.localizedDescription }
        }
        log = nil
        requestNames.removeAll()
        frameTask?.cancel()
        if bodyGone, !batches.isEmpty {
            do { try face.applyRemoteFrame(batches) } catch { ModuleLog.app("[face] the body's last frame was not drawn: %@", error.localizedDescription) }
        }
        batches.removeAll()
        face.disconnect()
        epoch = nil
        appliedBarriers.removeAll()
        let pending = waiting
        waiting.removeAll()
        abandoned.removeAll()
        receipts.removeAll()
        for (id, (act, reply)) in pending {
            if act.claim(), bodyGone { reply.resume(throwing: Self.away) }
            else { reply.resume(throwing: WireFailure(code: "face_reply_lost", message: "Lost connection while doing that. It may or may not have gone through.",
                cause: "Request \(id): \(error.localizedDescription). Its effects are unknown.", effects: .unknown)) }
        }
        for task in calls.values { task.cancel() }
        calls.removeAll()
        router?.disconnect()
        router = nil
        if let link { await link.close() }
        link = nil
        if case .failed = state { return }
        state = bodyGone ? .closed : .failed(detail)
        if bodyGone { WindowAway.shared.bodyLeft(leaving, finished: finished) }
    }

    private static func bodyIsGone(_ error: any Error) -> Bool {
        if case FaceWireError.io(let code) = error, code == POSIXErrorCode.EPIPE.rawValue { return true }
        if case FaceWireError.truncatedFrame = error { return true }
        var cause: NSError? = error as NSError
        while let current = cause {
            if current.domain == NSPOSIXErrorDomain, current.code == Int(POSIXErrorCode.EPIPE.rawValue) { return true }
            cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    @concurrent nonisolated static func openInheritedPipes() async throws -> FaceLink.Connection {
        let input = FileHandle.standardInput, output = FileHandle.standardOutput
        let link = try await FaceLink.Connection.open(input: input, output: output)
        do { try input.close(); try output.close(); return link }
        catch { await link.close(); throw error }
    }
}
