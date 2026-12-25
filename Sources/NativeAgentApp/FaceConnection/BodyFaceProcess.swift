import AppKit
import Darwin
import Foundation
import NativeAgentShared
import NativeAgentCore
import MacNerves
// Blueprint: | `BodyFaceProcess.swift` | Body-owned child process, started before the body stands and joined to it when it does (`join`), inherited pipes and explicit window reopening; a summon press is one call at a time, handing over activation only for an opened chat; what the user hands over and a reply typed into a notification start the process, when it is not up, without its window; process exit owns retirement; the windows of an earlier body stand (`standing`) until the new one relieves them, and one whose link this body gave up is left standing the same way; as this body goes it says whether it quits or is replaced and waits for no window |

actor BodyFaceProcess {
    private let app: URL
    private let executable: URL
    let standing: [WindowProcess]
    private let dataRoot: URL
    private var body: FaceBody?
    private var bodyWaiters: [UUID: CheckedContinuation<FaceBody, Error>] = [:]
    private var child: Process?
    private var childID: UUID?
    private var endpoint: BodyFaceConnection?
    private var launch: Task<BodyFaceConnection, Error>?
    private var summoning: Task<FaceReply, Error>?
    private var reader: Task<Void, Never>?
    private var retirement: Task<Void, Never>?
    private var leaving: BodyLeaving?
    private var exitWaiters: [CheckedContinuation<Void, Never>] = []

    init(bodyBundle: URL, dataRoot: URL) {
        app = bodyBundle.appendingPathComponent("Contents/Helpers/NativeAgentFace.app")
        executable = WindowProcess.executable(in: bodyBundle)
        standing = WindowProcess.standing(from: executable, under: getpid())
        self.dataRoot = dataRoot
        for window in standing { Self.follow(window) }
    }

    private static func follow(_ window: WindowProcess) {
        PersonOnlyWindows.faceStarted(processID: window.pid)
        Task {
            await window.gone()
            PersonOnlyWindows.faceExited(processID: window.pid)
        }
    }

    func join(_ body: FaceBody) {
        self.body = body
        let waiters = bodyWaiters
        bodyWaiters.removeAll()
        for waiter in waiters.values { waiter.resume(returning: body) }
    }

    private func joined() async throws -> FaceBody {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            if let body { return body }
            return try await withCheckedThrowingContinuation { bodyWaiters[id] = $0 }
        } onCancel: { Task { await self.stopWaiting(id) } }
    }

    private func stopWaiting(_ id: UUID) {
        bodyWaiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    private func parted(_ connection: UUID?, _ detail: String, _ acceptedWindowOpen: Bool) async {
        guard let body else { return ModuleLog.app("[face] window went before the body stood: %@", detail) }
        await body.disconnected(connection, detail, acceptedWindowOpen)
    }

    func open(quietly: Bool = false) async throws { try await connection(quietly: quietly).waitForAttachment() }

    func handBack() async {
        if let window = standing.first { await Self.handActivation(to: window.pid, bringing: true) }
    }

    func showWindow(destination: FaceDestination? = nil) async throws -> FaceReply {
        let endpoint = try await connection()
        if let pid = child?.processIdentifier { await Self.handActivation(to: pid) }
        return try await endpoint.call(.showMainWindow(destination: destination))
    }

    func summon(orShow destination: FaceDestination?) async throws -> FaceReply {
        let earlier = summoning
        let press = Task {
            _ = await earlier?.result
            let reply = try await connection().call(.summon)
            guard case .summoned(let chat) = reply else { return reply }
            guard let chat else { return try await showWindow(destination: destination) }
            if chat != .away, let pid = child?.processIdentifier { await Self.handActivation(to: pid, bringing: true) }
            return .acknowledged
        }
        summoning = press
        return try await press.value
    }

    func handOver(_ handed: HandOver) async throws -> FaceReply {
        let earlier = summoning
        let press = Task {
            _ = await earlier?.result
            let reply = try await connection(quietly: true).call(.handOver(handed))
            guard case .summoned(let chat) = reply else { return reply }
            if chat != nil, let pid = child?.processIdentifier { await Self.handActivation(to: pid, bringing: true) }
            return .acknowledged
        }
        summoning = press
        return try await press.value
    }

    func showWaiting() async throws -> FaceReply {
        let endpoint = try await connection()
        if let pid = child?.processIdentifier { await Self.handActivation(to: pid) }
        return try await endpoint.call(.showWaiting)
    }

    func carry(_ reply: BannerReply) async throws -> FaceReply {
        try await connection(quietly: true).call(.replyToBanner(reply))
    }

    @MainActor private static func handActivation(to pid: pid_t, bringing: Bool = false) {
        guard let window = NSRunningApplication(processIdentifier: pid) else { return }
        NSApp.activate()
        NSApp.yieldActivation(to: window)
        if bringing { window.activate(from: .current) }
    }

    func call(_ call: FaceCall, connection: UUID? = nil) async throws -> FaceReply {
        guard let endpoint else { throw FaceWireError.disconnected }
        return try await endpoint.call(call, connection: connection)
    }

    private func connection(quietly: Bool = false) async throws -> BodyFaceConnection {
        guard leaving == nil else { throw FaceWireError.disconnected }
        if let launch { return try await launch.value }
        if let child, let id = childID {
            let accepts = await endpoint?.acceptsWindowRequests == true, left = await endpoint?.windowLeft == true
            if childID == id, !accepts || !child.isRunning {
                if left || !child.isRunning { await withCheckedContinuation { exitWaiters.append($0) } } else { letGo() }
            }
        }
        await retirement?.value
        try Task.checkCancellation()
        guard leaving == nil else { throw FaceWireError.disconnected }
        if let launch { return try await launch.value }
        if let endpoint { return endpoint }
        guard child == nil else {
            throw WireFailure(code: "face_process_exiting", message: "The NativeAgent window is closing.",
                              cause: "Wait for its process to exit before opening another window.", effects: .none)
        }
        let task = Task { try await spawn(quietly: quietly) }
        launch = task
        do {
            let endpoint = try await task.value
            launch = nil
            return endpoint
        } catch { launch = nil; throw error }
    }

    private func spawn(quietly: Bool) async throws -> BodyFaceConnection {
        let log = try await FaceLinkLog.open(dataRoot: dataRoot, role: .body)
        if !quietly { await Self.yieldActivation(to: app) }
        guard leaving == nil else { throw FaceWireError.disconnected }
        let relieves = !WindowProcess.standing(from: executable, under: getpid()).isEmpty
        let process = Process()
        let toFace = Pipe(), fromFace = Pipe()
        var handles = [toFace.fileHandleForReading, toFace.fileHandleForWriting,
                       fromFace.fileHandleForReading, fromFace.fileHandleForWriting]
        process.executableURL = executable
        var environment = ManagedProcess.agentEnvironment()
        environment["NATIVEAGENT_FACE_DATA_ROOT"] = dataRoot.path
        if quietly { environment[FaceEnvelope.quietKey] = "1" }
        process.environment = environment
        process.standardInput = toFace
        process.standardOutput = fromFace
        process.arguments = [WindowProcess.mark, "YES"]
        process.standardError = FileHandle.standardError
        let id = UUID()
        process.terminationHandler = { process in
            let pid = process.processIdentifier, status = process.terminationStatus
            Task { await self.exited(id, pid: pid, status: status) }
        }
        do {
            try process.run()
            child = process
            childID = id
            PersonOnlyWindows.faceStarted(processID: process.processIdentifier)
            let childHandles = [toFace.fileHandleForReading, fromFace.fileHandleForWriting]
            handles.removeAll { handle in childHandles.contains { $0 === handle } }
            try Self.closeHandles(childHandles)
            let link = try await FaceLink.Connection.open(input: fromFace.fileHandleForReading, output: toFace.fileHandleForWriting)
            let parentHandles = handles
            handles.removeAll()
            do { try Self.closeHandles(parentHandles) }
            catch { await link.close(); throw error }
            guard childID == id else { await link.close(); throw FaceWireError.disconnected }
            let processID = process.processIdentifier
            let endpoint = BodyFaceConnection(link: link, log: log, opensWindow: !quietly || relieves, body: { try await self.joined() },
                connected: { connection in
                    try await MacInputRouting.faceConnected(connection, processID: processID)
                    try await self.joined().connected(connection)
                }, ending: { connection in
                    BodyFaceDoctor.disconnect(connection)
                }, disconnected: { connection, detail, acceptedWindowOpen in
                    if let connection { await MacInputRouting.faceDisconnected(connection) }
                    await self.parted(connection, detail, acceptedWindowOpen)
                })
            self.endpoint = endpoint
            reader = Task { await endpoint.run() }
            return endpoint
        } catch {
            do { try Self.closeHandles(handles) }
            catch let cleanup {
                throw WireFailure(code: "face_launch_cleanup_failed", message: "The NativeAgent window did not launch cleanly.",
                    cause: "\(error.localizedDescription)\nPipe cleanup: \(cleanup.localizedDescription)", effects: .unknown)
            }
            throw error
        }
    }

    @MainActor private static func yieldActivation(to app: URL) {
        guard NSApp.isActive, let id = Bundle(url: app)?.bundleIdentifier else { return }
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: id)
    }

    private static func closeHandles(_ handles: [FileHandle]) throws {
        var failures: [String] = []
        for handle in handles {
            do { try handle.close() }
            catch { failures.append(error.localizedDescription) }
        }
        if !failures.isEmpty {
            throw WireFailure(code: "face_pipe_close_failed", message: "A NativeAgent window pipe did not close.",
                              cause: failures.joined(separator: "\n"), effects: .unknown)
        }
    }

    private func exited(_ id: UUID, pid: Int32, status: Int32) async {
        PersonOnlyWindows.faceExited(processID: pid)
        guard childID == id else { return }
        letGo(because: WireFailure(code: "face_process_exited", message: "The NativeAgent window process exited.",
                                   cause: "Exit status \(status)", effects: .unknown))
        endWaits()
        await retirement?.value
    }

    private func endWaits() {
        let waiters = exitWaiters
        exitWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func letGo(because failure: any Error = FaceWireError.disconnected) {
        let endpoint = endpoint, reader = reader
        child = nil; childID = nil; self.endpoint = nil; self.reader = nil
        reader?.cancel()
        retirement = Task {
            await endpoint?.close(failure)
            await endpoint?.joinClose()
            await reader?.value
        }
    }

    func close(_ leaving: BodyLeaving) async {
        guard self.leaving == nil else { return }
        self.leaving = leaving
        if leaving == .quit { for window in WindowProcess.standing(from: executable, under: getpid()) { window.leave() } }
        endWaits()
        _ = await launch?.result
        let endpoint = endpoint, reader = reader
        await endpoint?.leave(leaving)
        await endpoint?.close()
        await endpoint?.joinClose()
        await retirement?.value
        await reader?.value
    }
}
