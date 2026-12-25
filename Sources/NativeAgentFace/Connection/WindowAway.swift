import AppKit
import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `WindowAway.swift` | `WindowAway`: a window whose body has gone. It waits until the system lists that body no longer, since an app opened before then goes to the dead one; a body that said it is being replaced comes back by whoever replaced it, and one that ended without a word is opened again from here, unless it ended before its launch had finished (before it took this window's attach) twice running: then the line says so and has the button (`startAgain`). A later body that comes and goes while no new window stands counts the same way. The user's quit meanwhile goes to the body that has come since (`quitNext`). What the window says of it (`line`) shows after a second without a body; that second decides nothing |

@MainActor @Observable
final class WindowAway {
    static let shared = WindowAway()
    private static let unfinishedKey = "NativeAgent.body.unfinishedLaunches"

    enum Line: Equatable {
        case restarting, stopped(String)

        var words: String {
            switch self {
            case .restarting: "Restarting…"
            case .stopped(let why): why
            }
        }
    }

    private var now: Line?
    private var isShown = false
    var line: Line? { isShown ? now : nil }
    @ObservationIgnored private var bodies: NSKeyValueObservation?
    @ObservationIgnored private var followed: Set<Int32> = []

    private var unfinished: Int {
        get { UserDefaults.standard.integer(forKey: Self.unfinishedKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.unfinishedKey) }
    }

    func bodyStands() { unfinished = 0 }

    func bodyLeft(_ word: BodyLeaving?, finished: Bool) {
        guard now == nil, word != .quit, !FaceAppDelegate.leaving else { return }
        now = .restarting
        FaceSession.shared.model.picture.keepNow()
        Task {
            try? await Task.sleep(for: .seconds(1))
            isShown = true
        }
        let body = NSRunningApplication(processIdentifier: FaceAppDelegate.body)
        followed.insert(FaceAppDelegate.body)
        bodies = NSWorkspace.shared.observe(\.runningApplications) { _, _ in
            Task { @MainActor in WindowAway.shared.follow() }
        }
        follow()
        Task {
            if let body { await Self.gone(body) }
            if word == nil { ended(finished: finished) }
        }
    }

    private static func gone(_ body: NSRunningApplication) async {
        let (life, end) = AsyncStream<Void>.makeStream()
        let watch = body.observe(\.isTerminated, options: .initial) { body, _ in if body.isTerminated { end.finish() } }
        for await _ in life {}
        watch.invalidate()
    }

    private func follow() {
        guard let id = Bundle(url: FaceAppDelegate.bodyApp)?.bundleIdentifier else { return }
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) where followed.insert(app.processIdentifier).inserted {
            now = .restarting
            let body = app.processIdentifier
            Task {
                await Self.gone(app)
                guard let window = Bundle.main.executableURL, WindowProcess.standing(from: window, under: body).isEmpty else { return }
                ended(finished: false)
            }
        }
    }

    private func ended(finished: Bool) {
        unfinished = finished ? 0 : unfinished + 1
        if unfinished < 2 { open() } else { now = .stopped("I stopped twice while starting.") }
    }

    func quitNext() {
        guard let id = Bundle(url: FaceAppDelegate.bodyApp)?.bundleIdentifier else { return }
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) where app.processIdentifier != FaceAppDelegate.body { app.terminate() }
    }

    func startAgain() {
        unfinished = 0
        open()
    }

    private func open() {
        now = .restarting
        let quietly = NSWorkspace.OpenConfiguration()
        quietly.activates = false
        NSWorkspace.shared.openApplication(at: FaceAppDelegate.bodyApp, configuration: quietly) { _, error in
            guard let error else { return }
            let why = "I couldn't start. " + error.localizedDescription
            Task { @MainActor in WindowAway.shared.now = .stopped(why) }
        }
    }
}
