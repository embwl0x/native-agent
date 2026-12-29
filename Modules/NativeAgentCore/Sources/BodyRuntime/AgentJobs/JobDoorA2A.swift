import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import Synchronization
// Blueprint: | `JobDoorA2A.swift` | `A2AJobDoor`: a job as an A2A task under its attempt's message id, followed by its saved task id through read failures until it ends or is refused for good, asked to stop once with what was sent and answered saved, read first after a restart, and stopped only as the other side says so; its returned artifacts are written into the job's folder |

struct A2AJobDoor: JobRunner {
    private struct ReadRefused: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private final class Following: Sendable {
        private struct Held {
            var halts: [JobHalt] = []
            var rest: Task<Void, Never>?
        }
        private let held = Mutex(Held())

        var halts: [JobHalt] { held.withLock { $0.halts } }

        func halt(_ how: JobHalt) {
            let rest = held.withLock { held in
                held.halts.append(how)
                return held.rest
            }
            rest?.cancel()
        }

        func rest(_ pause: Duration, seen: Int) async {
            let rest = held.withLock { held -> Task<Void, Never>? in
                guard held.halts.count == seen else { return nil }
                let rest = Task<Void, Never> { _ = try? await Task.sleep(for: pause) }
                held.rest = rest
                return rest
            }
            await rest?.value
        }
    }

    struct Link: Sendable {
        let interface: AgentA2AWire.Interface
        let token: String?
    }

    func serves(_ contact: AgentPeerContact) -> Bool { contact.transport == .a2a && contact.ability == nil }

    func start(_ job: JobStart) async throws -> JobRun {
        if let earlier = job.attempt.earlier {
            guard let task = earlier.called ?? job.session else { throw JobRefusal("it had returned no task that could be read.") }
            return Self.follow(job, task: task, first: nil, link: nil, earlier: earlier)
        }
        let name = job.contact.name
        let link = try await Self.link(job.contact)
        let request = try AgentA2AWire.messageRequest(text: job.attempt.words, messageID: job.attempt.id, interface: link.interface,
                                                      requestID: UUID().uuidString.lowercased(), streaming: false)
        try job.attempt.claim(after: "start", session: nil)
        let first: AgentA2AWire.Result
        do { first = try await Self.exchange(request, link: link, contact: job.contact, task: nil) }
        catch AgentA2AWire.WireError.remote(code: _, message: let message) {
            AgentJobs.keep(job.job, store: job.attempt.store) { $0.attempt?.refusedAt = Date() }
            let (stream, continuation) = AsyncThrowingStream<JobEvent, Error>.makeStream()
            JobDoorOut(continuation, contact: job.contact).send(.ended(.failed("\(name) refused the job: \(message)"), theirs: true))
            return JobRun(events: stream, halt: { _ in })
        }
        let task = first.kind == "task" ? first.taskID : nil
        AgentJobs.keep(job.job, store: job.attempt.store) {
            $0.received(at: Date(), answering: first.state == "working")
            if first.state == "rejected" { $0.attempt?.refusedAt = Date() }
            $0.session = task
            $0.attempt?.called = task ?? first.messageID
        }
        return Self.follow(job, task: task, first: first, link: link)
    }

    static func link(_ peer: AgentPeerContact) async throws -> Link {
        let token: String?
        do { token = peer.credentialKey == nil ? nil : try AgentPeerCredentials.read(peerID: peer.id) }
        catch { throw JobRefusal("\(peer.name)'s key could not be read: \(error.localizedDescription).") }
        if peer.credentialKey != nil, token == nil {
            throw ReadRefused(message: "\(peer.name)'s key is not in Keychain. Connect it again with the key it gives you.")
        }
        let checked = await AgentPeerDiscovery.a2aCheck(conversation: AgentConversationContext(), peer, bearerToken: token, sending: true)
        guard let interface = checked.interface else {
            throw JobRefusal(checked.receipt["detail"]?.stringValue ?? "\(peer.name)'s agent card could not be checked.")
        }
        return Link(interface: interface, token: token)
    }

    static func exchange(_ request: AgentA2AWire.Request, link: Link, contact: AgentPeerContact, task: String?) async throws -> AgentA2AWire.Result {
        let response = try await AgentPeerHTTP.send(conversation: AgentConversationContext(), request, bearerToken: link.token)
        if [401, 403].contains(response.statusCode) {
            throw ReadRefused(message: "\(contact.name) refused the saved key (HTTP \(response.statusCode)). Connect it again with the key it gives you.")
        }
        guard (200..<300).contains(response.statusCode), let payload = response.json else {
            throw JobDoorFailure("\(contact.name) answered HTTP \(response.statusCode) with no readable task")
        }
        return try AgentA2AWire.normalizeResponse(payload, interface: link.interface, expectedRequestID: request.requestID, expectedTaskID: task)
    }

    static func read(_ task: String, contact: AgentPeerContact) async throws -> (result: AgentA2AWire.Result, link: Link) {
        let link = try await Self.link(contact)
        return (try await exchange(AgentA2AWire.taskRequest(taskID: task, interface: link.interface), link: link, contact: contact, task: task), link)
    }

    static func follow(_ job: JobStart, task: String?, first: AgentA2AWire.Result?, link: Link?, earlier: AgentJob.Attempt? = nil) -> JobRun {
        let (stream, continuation) = AsyncThrowingStream<JobEvent, Error>.makeStream()
        let out = JobDoorOut(continuation, contact: job.contact)
        let following = Following()
        Task.detached(priority: .utility) { await drive(job, task: task, first: first, link: link, earlier: earlier, out: out, following: following) }
        continuation.onTermination = { if case .cancelled = $0 { following.halt(.quit) } }
        return JobRun(events: stream, halt: { following.halt($0) })
    }

    private static func question(_ result: AgentA2AWire.Result, task: String, interface: AgentA2AWire.Interface?,
                                 contact: AgentPeerContact) -> JobPermissionRequest {
        let words = result.parts.compactMap { value -> String? in
            guard let interface else { return value.objectValue?["text"]?.stringValue }
            return (try? AgentA2AWire.canonicalPart(value, version: interface.version))?.objectValue?["text"]?.stringValue
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return JobPermissionRequest(id: "a2a-" + SHA256Hex.of(utf8: [task, result.messageID ?? "", result.state, words].joined(separator: "\u{1f}")),
            title: "\(contact.name) asks for \(result.needsInput ? "more input" : "access")",
            subject: words.isEmpty ? nil : String(words.prefix(2000)), asks: result.needsInput ? .agent : .user,
            how: "Answer with agent.message {agent: \"peer:\(contact.id)\", task_id: \"\(task)\"}.", theirs: [.subject])
    }

    private static func drive(_ job: JobStart, task: String?, first: AgentA2AWire.Result?, link opened: Link?, earlier: AgentJob.Attempt?, out: JobDoorOut,
                              following: Following) async {
        let name = job.contact.name
        var link = opened, latest = first
        if first != nil { out.send(.accepted) }
        var asking: String?, said = "", unreadable = ""
        var stopped = earlier?.stopSent.map { "The stop was sent \(NativeTimestampFormat.local($0)). " + (earlier?.stopAnswer ?? "No answer to it was recorded.") }
        var pause: Duration = .seconds(5)
        var rests = first != nil, asked = earlier?.stopSent != nil
        let store = job.attempt.store
        func answered(_ words: String) {
            stopped = words
            AgentJobs.keep(job.job, store: store) { $0.attempt?.stopAnswer = String(words.prefix(500)) }
        }
        while let task, latest?.terminal != true {
            if let result = latest {
                if result.needsInput || result.needsAuthentication {
                    let request = question(result, task: task, interface: link?.interface, contact: job.contact)
                    if request.id != asking { asking = request.id; out.send(.needsYou(request)) }
                } else if asking != nil || said.isEmpty {
                    asking = nil
                    out.send(.answered(nil))
                }
                if result.state != said { said = result.state; out.send(.working(note: "Its task is \(said).")) }
            }
            let halts = following.halts
            if halts.contains(.quit) {
                let read = unreadable.isEmpty ? said.isEmpty ? "It had not been read yet" : "Its task was last read as \(said)"
                    : "Its last read failed (\(unreadable))"
                return out.send(.ended(.unknown("\(read), and it is no longer followed, so how it ended is unknown.")))
            }
            if let why = stopped, latest != nil { stopped = nil; out.send(.stopUnconfirmed(why)) }
            let wanted = !asked && latest != nil && (earlier?.stop != nil || halts.contains(.stop))
            if rests, !wanted || !unreadable.isEmpty { await following.rest(pause, seen: halts.count); pause = min(pause * 2, .seconds(60)) }
            rests = true
            let stopping = !asked && latest != nil && (earlier?.stop != nil || following.halts.contains(.stop))
            do {
                let current: Link
                if let link { current = link } else { current = try await Self.link(job.contact) }
                link = current
                if stopping {
                    let request = try AgentA2AWire.cancelRequest(taskID: task, interface: current.interface)
                    try store.update(job.job) { $0.attempt?.stopSent = Date() }
                    asked = true
                    do {
                        latest = try await exchange(request, link: current, contact: job.contact, task: task)
                    } catch AgentA2AWire.WireError.remote(code: _, message: let message) { answered("It answered the stop with: \(message)") }
                    if let latest, !latest.terminal, stopped == nil { answered("It was asked to stop and its task is still \(latest.state).") }
                    if stopped == nil { continue }
                }
                latest = try await exchange(try AgentA2AWire.taskRequest(taskID: task, interface: current.interface), link: current,
                                            contact: job.contact, task: task)
                if let latest, said != latest.state {
                    AgentJobs.keep(job.job, store: store) {
                        $0.received(at: Date(), answering: latest.state == "working")
                        if latest.state == "rejected" { $0.attempt?.refusedAt = Date() }
                    }
                }
                if !unreadable.isEmpty { unreadable = ""; out.send(.working(note: "Its task is \(latest?.state ?? "read") again.")) }
            } catch AgentA2AWire.WireError.remote(code: -32001, message: let message) {
                return out.send(.ended(.unknown("\(name) no longer has task \(task) (\(message)), so how it ended is unknown.", lost: .gone)))
            } catch let refused as ReadRefused {
                return out.send(.ended(.unknown("Its task \(task) can no longer be read: \(refused.message) How it ended is unknown.", lost: .unreadable)))
            } catch {
                if stopping {
                    stopped = (asked ? "Its stop was sent and not confirmed: " : "Its stop has not gone out yet: ") + error.localizedDescription
                }
                guard error.localizedDescription != unreadable else { continue }
                unreadable = error.localizedDescription
                out.send(.working(note: "Its task could not be read (\(unreadable)); reading it again."))
            }
        }
        guard let result = latest else { return out.send(.ended(.unknown("\(name) answered with no task that could be read.", lost: .unmatched))) }
        switch result.deliveryOutcome {
        case .delivered?:
            guard let link else { return out.send(.ended(.unknown("\(name)'s answer could not be read.", lost: .unreadable))) }
            let kept = Self.keep(result, interface: link.interface, job: job)
            out.send(.deliverable(JobDeliverable(artifacts: kept.files, report: result.text.isEmpty ? nil : result.text,
                                                model: nil, inventoryFailure: kept.gap)))
            out.send(.ended(kept.gap.map(JobOutcome.failed) ?? .finished))
        case .failed(let failure)?:
            if let partial = JobDeliverable.partial(result.text, model: nil) { out.send(.deliverable(partial)) }
            out.send(.ended(.failed("\(name)'s task failed: \(failure.localizedDescription)"), theirs: true))
        case nil:
            if let partial = JobDeliverable.partial(result.text, model: nil) { out.send(.deliverable(partial)) }
            if result.state == "canceled" {
                out.send(.ended(.stopped("\(name) cancelled its task")))
            } else {
                let detail = result.text.isEmpty ? "" : ": " + String(result.text.prefix(500))
                out.send(.ended(.failed("\(name)'s task ended \(result.state)" + detail), theirs: !detail.isEmpty))
            }
        }
    }

    static func keep(_ result: AgentA2AWire.Result, interface: AgentA2AWire.Interface, job: JobStart) -> (files: [URL], gap: String?) {
        var pieces: [(name: String, data: Data)] = [], skipped: [String] = []
        func canonical(_ value: JSONValue) -> [String: JSONValue]? {
            do { return try AgentA2AWire.canonicalPart(value, version: interface.version).objectValue }
            catch { skipped.append("an unreadable part (\(error.localizedDescription))"); return nil }
        }
        for value in result.parts {
            guard let part = canonical(value) else { continue }
            guard let raw = part["raw"]?.stringValue else {
                if let url = part["url"]?.stringValue {
                    skipped.append("\(part["filename"]?.stringValue ?? "a returned file") at \(url), which was not fetched")
                }
                continue
            }
            guard let bytes = Data(base64Encoded: raw) else { skipped.append("a file part that is not base64"); continue }
            pieces.append((part["filename"]?.stringValue ?? "returned-file", bytes))
        }
        for (index, value) in result.artifacts.enumerated() {
            let artifact = value.objectValue ?? [:]
            let title = artifact["name"]?.stringValue ?? artifact["artifactId"]?.stringValue ?? "artifact-\(index + 1)"
            var text: [String] = [], data: [JSONValue] = []
            for value in artifact["parts"]?.arrayValue ?? [] {
                guard let part = canonical(value) else { continue }
                if let words = part["text"]?.stringValue { text.append(words) }
                else if let raw = part["raw"]?.stringValue {
                    guard let bytes = Data(base64Encoded: raw) else { skipped.append("a file part of \(title) that is not base64"); continue }
                    pieces.append((part["filename"]?.stringValue ?? title, bytes))
                } else if let value = part["data"] { data.append(value) }
                else if let url = part["url"]?.stringValue { skipped.append("\(title) at \(url), which was not fetched") }
            }
            if !text.isEmpty { pieces.append((title + ".md", Data(text.joined(separator: "\n\n").utf8))) }
            if !data.isEmpty {
                do { pieces.append((title + ".json", try (data.count == 1 ? data[0] : .array(data)).serializedData(pretty: true))) }
                catch { skipped.append("the data of \(title) (\(error.localizedDescription))") }
            }
        }
        guard !pieces.isEmpty else { return ([], skipped.isEmpty ? nil : "Not kept: " + skipped.joined(separator: "; ") + ".") }
        guard job.envelope.writes, let folder = job.folder else {
            let names = pieces.map(\.name).joined(separator: ", ")
            return ([], "Returned \(pieces.count) file\(pieces.count == 1 ? "" : "s") (\(names)) that this job may not write; the words are in its report.")
        }
        var files: [URL] = []
        for piece in pieces {
            let (url, there) = unique(safe(piece.name), holding: piece.data, in: folder)
            do {
                if !there { try piece.data.write(to: url, options: [.withoutOverwriting]) }
                if !files.contains(url) { files.append(url) }
            } catch { skipped.append("\(piece.name) (\(error.localizedDescription))") }
        }
        return (files, skipped.isEmpty ? nil : "Not kept: " + skipped.joined(separator: "; ") + ".")
    }

    static func safe(_ name: String) -> String {
        let plain = name.split(whereSeparator: { $0 == "/" || $0 == ":" || $0 == "\\" }).last.map(String.init) ?? ""
        let kept = String(plain.filter { !$0.isNewline && $0.asciiValue.map { $0 >= 32 } ?? true }.drop { $0 == "." || $0 == " " }.prefix(120))
        return kept.isEmpty ? "returned-file" : kept
    }

    static func unique(_ name: String, holding data: Data, in folder: URL) -> (url: URL, there: Bool) {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var url = folder.appendingPathComponent(name)
        var count = 2
        while FileManager.default.fileExists(atPath: url.path) {
            if FileManager.default.contents(atPath: url.path) == data { return (url, true) }
            url = folder.appendingPathComponent(base + " \(count)" + (ext.isEmpty ? "" : "." + ext))
            count += 1
        }
        return (url, false)
    }
}
