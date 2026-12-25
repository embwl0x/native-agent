import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `WorkPaneState+Made.swift` | `pickMade` respects the user’s pick. The Work pane and HUD report the mounted piece through `MadeSeen` and `MadeSightHeard`. `settledMade` waits for that report on the current shelf and checks a shown picture against the preview and drawing before answering. Closing, covering or stopping ends the wait. |

struct MadeSeen: PreferenceKey, Equatable, Sendable {
    let sight: MadeSight
    let picture: String?

    static let defaultValue: MadeSeen? = nil
    static func reduce(value: inout MadeSeen?, nextValue: () -> MadeSeen?) { value = value ?? nextValue() }

    @MainActor func current(in appModel: AppModel) -> Bool {
        guard let picture, let version = sight.version else { return true }
        let key = FaceKey.makePreview(reference: sight.reference, version: version)
        guard let preview = appModel.face.slot(key).value(as: MakePreviewFace.self), preview.revision == picture else { return false }
        guard sight.state == .shown else { return true }
        return preview.state == .ready && MadePictures.of(sight.reference + "/" + version).ready(for: picture)
    }
}

struct MadeSightHeard: ViewModifier {
    let hud: Bool
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @State private var made: MadeSeen?

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(MadeSeen.self) { made = $0 }
            .onChange(of: made, initial: true) { _, now in if !quietOffscreenRead { WorkPaneState.shared.sees(now, hud: hud) } }
            .onDisappear { if !quietOffscreenRead { WorkPaneState.shared.sees(nil, hud: hud) } }
    }
}

extension WorkPaneState {
    func pickMade(_ reference: String, _ version: String?) {
        if let picked = selectedMakeVersions[reference], agentPicks[reference] != picked { return }
        if selectedMakeVersions[reference] != version { selectedMakeVersions[reference] = version }
        agentPicks[reference] = version
    }

    func sees(_ sight: MadeSeen?, hud: Bool) {
        guard made[hud] != sight else { return }
        made[hud] = sight
        madeMoved()
    }

    func madeMoved() {
        madeWait?.resume()
        madeWait = nil
    }

    func settledMade(_ reference: String, appModel: AppModel) async throws -> MadeSight? {
        let covering = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { WorkPaneState.shared.madeMoved() }
        }
        defer { NotificationCenter.default.removeObserver(covering) }
        while true {
            try Task.checkCancellation()
            let stands = withObservationTracking { standsOpen(reference, appModel: appModel) } onChange: {
                Task { @MainActor in WorkPaneState.shared.madeMoved() }
            }
            guard stands else { return nil }
            if let seen = made[HUDController.shared.isOn], seen.sight.reference == reference, seen.sight.state != .drawing,
               seen.sight.pick == selectedMakeVersions[reference], seen.current(in: appModel),
               seen.sight.newest == appModel.face.slot(.makeShelf).value(as: MakeShelfFace.self)?.versions.last(where: { $0.reference == reference })?.version {
                var sight = seen.sight
                sight.userPicked = sight.pick != nil && agentPicks[reference] != sight.pick
                return sight
            }
            let wait = madeWait ?? ScopedWaiter()
            madeWait = wait
            await wait.park()
        }
    }

    private func standsOpen(_ reference: String, appModel: AppModel) -> Bool {
        let hud = HUDController.shared
        if hud.isOn {
            return hud.work == .make(ref: reference) && hud.inView(.work)
        }
        return isOpen && tab == .make(ref: reference) && Self.visibleChat(appModel)
    }
}
