import AppKit
import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `ShellReach+Ahead.swift` | Each page the window's places can open, laid once out of sight while nothing runs and the main run loop rests, one after another, each read once without a subscription before the next, so its first opening is a change of opacity; then the small chat, if it is on. Memory pressure ends the laying and gives the laid pages back |

extension ShellReach {
    func layAhead(_ model: AppModel, profile: String) async {
        while let row = await ahead(model, profile: profile) {
            laid.append(row)
            guard let page = row.doorPage else { continue }
            _ = try? await model.client.act(.layPage(page)).checkedAcknowledgement()
        }
    }

    func giveBack() async {
        for await level in MemoryPressureSense.changes where level != .normal { laid = [] }
    }

    private func ahead(_ model: AppModel, profile: String) async -> ShellRailRow? {
        for await quiet in Observations({ Self.isQuiet(model) }) where quiet {
            await Self.rest()
            if Self.isQuiet(model) { break }
        }
        guard !Task.isCancelled, !MemoryPressureSense.isShort, let layout = model.shellLayout else { return nil }
        let rows = ShellSurface.shown(layout, profile: profile).flatMap(\.pages)
        if let row = rows.first(where: { $0 != .item(.chat) && !laid.contains($0) }) { return row }
        ShotgunController.shared.layAhead()
        return nil
    }

    private static func isQuiet(_ model: AppModel) -> Bool {
        model.client.isConnected && model.shellLayout != nil && !model.face.stands(.sessions)
            && model.turnSessionsFace?.activeTurnIDs.isEmpty != false
    }

    static func rest() async {
        let rested = ScopedWaiter()
        let watch = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue, false, .max) { _, _ in
            rested.resume()
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), watch, .defaultMode)
        await rested.park()
        CFRunLoopObserverInvalidate(watch)
    }
}
