import AppKit
import BodyRuntime
import Darwin
import Foundation
import NativeAgentShared
import Observation
import SwiftUI
// Blueprint: | `MoveIn.swift` | The first screen of a copy opened from a disk image or a temporary place: one button copies it to Applications (the user's own when the shared one can't be written), opens it there and ejects the image; an older copy there goes to the Trash first, a newer one is opened instead, a running one is never touched |

@MainActor @Observable
final class MoveIn {
    struct Place: Sendable {
        let app: URL
        let standing: Standing
        enum Standing: Sendable { case free, older, current }
    }

    private static let camefrom = "MovedInFromVolume"
    private static var window: NSWindow?

    let place: Place
    private(set) var moving = false
    private(set) var problem: String?

    private init(_ place: Place) { self.place = place }

    static func run() {
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        let move = MoveIn(place(among: [URL(fileURLWithPath: "/Applications", isDirectory: true), home]))
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "NativeAgent"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: MoveInView(move: move))
        self.window = window
        let closed = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in exit(0) }
        defer { NotificationCenter.default.removeObserver(closed) }
        NSApp.setActivationPolicy(.regular)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        NSApp.run()
    }

    static func ejectWhereItCameFrom() {
        guard let path = UserDefaults.standard.string(forKey: camefrom) else { return }
        UserDefaults.standard.removeObject(forKey: camefrom)
        let volume = URL(fileURLWithPath: path, isDirectory: true)
        guard isOurImage(volume) else { return }
        Task.detached(priority: .utility) {
            do { try NSWorkspace.shared.unmountAndEjectDevice(at: volume) }
            catch { ModuleLog.app("[launch] the disk image stayed mounted: %@", error.localizedDescription) }
        }
    }

    func move() async {
        guard !moving else { return }
        (moving, problem) = (true, nil)
        do {
            if place.standing != .current {
                let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                guard !running.contains(where: { $0.bundleURL?.standardizedFileURL == place.app.standardizedFileURL && !$0.isTerminated }) else {
                    throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "The copy in Applications is still open. Quit it, then press again."])
                }
                try await Self.copy(Bundle.main.bundleURL, to: place.app, replacing: place.standing == .older)
            }
            UserDefaults.standard.set(Self.image?.path, forKey: Self.camefrom)
            try AppRelaunch.openAfterExit(place.app)
            exit(0)
        } catch { (moving, problem) = (false, error.localizedDescription) }
    }

    private static func place(among folders: [URL]) -> Place {
        let files = FileManager.default, name = "NativeAgent.app"
        for folder in folders {
            let app = folder.appendingPathComponent(name, isDirectory: true)
            guard let there = Bundle(url: app), there.bundleIdentifier == Bundle.main.bundleIdentifier else { continue }
            guard build(there).compare(build(.main), options: .numeric) == .orderedAscending else { return .init(app: app, standing: .current) }
            if files.isWritableFile(atPath: folder.path) { return .init(app: app, standing: .older) }
        }
        let open = folders.first { files.isWritableFile(atPath: $0.path) && !files.fileExists(atPath: $0.appendingPathComponent(name).path) }
        return .init(app: (open ?? folders[folders.count - 1]).appendingPathComponent(name, isDirectory: true), standing: .free)
    }

    private static func build(_ bundle: Bundle) -> String { bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }

    private static var image: URL? {
        var opened = Bundle.main.bundleURL
        if opened.path.contains("/AppTranslocation/") {
            var mount = statfs()
            guard unsafe statfs(opened.path, &mount) == 0 else { return nil }
            let from = unsafe withUnsafeBytes(of: &mount.f_mntfromname) { unsafe String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            opened = URL(fileURLWithPath: from, isDirectory: true)
        }
        guard let volume = (try? opened.resourceValues(forKeys: [.volumeURLKey]))?.volume, isOurImage(volume) else { return nil }
        return volume
    }

    private static func isOurImage(_ volume: URL) -> Bool {
        (try? volume.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
            && Bundle(url: volume.appendingPathComponent("NativeAgent.app", isDirectory: true))?.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    private nonisolated static func leaveQuarantine(_ app: String) {
        let inside = FileManager.default.enumerator(atPath: app)?.compactMap { $0 as? String } ?? []
        for path in [app] + inside.map({ app + "/" + $0 }) { _ = unsafe removexattr(path, "com.apple.quarantine", XATTR_NOFOLLOW) }
    }

    @concurrent private static func copy(_ bundle: URL, to app: URL, replacing: Bool) async throws {
        let files = FileManager.default, folder = app.deletingLastPathComponent()
        let arriving = folder.appendingPathComponent(".NativeAgent-arriving.app", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        if files.fileExists(atPath: arriving.path) { try files.removeItem(at: arriving) }
        do {
            try files.copyItem(at: bundle, to: arriving)
            leaveQuarantine(arriving.path)
            if replacing, files.fileExists(atPath: app.path) { try files.trashItem(at: app, resultingItemURL: nil) }
            try files.moveItem(at: arriving, to: app)
        } catch {
            try? files.removeItem(at: arriving)
            throw error
        }
    }
}

private struct MoveInView: View {
    let move: MoveIn

    var body: some View {
        VStack(spacing: NativeAgentSpacing.lg) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityHidden(true)
            VStack(spacing: NativeAgentSpacing.sm) {
                Text(move.place.standing == .current ? "I’m already in Applications" : "Let’s move to Applications")
                    .font(.title2.weight(.semibold)).foregroundStyle(NativeAgentMaterial.text)
                Text(why).font(.body).foregroundStyle(NativeAgentMaterial.secondary)
            }
            if let problem = move.problem { Text(problem).font(.callout).foregroundStyle(NativeAgentMaterial.failure) }
            Button { Task { await move.move() } } label: { Text(label) }
                .buttonStyle(.nativeAgentMain).keyboardShortcut(.defaultAction).disabled(move.moving)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(NativeAgentSpacing.section)
        .padding(.top, NativeAgentSpacing.sm)
        .frame(width: 400)
        .background(NativeAgentMaterial.room)
    }

    private var why: String {
        let folder = move.place.app.path.hasPrefix(NSHomeDirectory()) ? "your Applications folder" : "Applications"
        if move.place.standing == .current { return "The copy in \(folder) is the same version or newer. I’ll open it for you." }
        let replace = move.place.standing == .older ? " I’ll put the older copy in the Trash." : ""
        return "I can’t update from a disk image or temporary folder. I’ll copy myself to \(folder) and open there." + replace
    }

    private var label: String {
        if move.place.standing == .current { return move.moving ? "Opening…" : "Open installed copy" }
        return move.moving ? "Moving…" : "Move to Applications"
    }
}
