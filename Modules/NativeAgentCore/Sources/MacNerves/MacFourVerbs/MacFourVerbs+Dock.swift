import ApplicationServices
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacFourVerbs+Dock.swift` | `MacFourVerbs`: the Dock's items: one named, or pointed at in a picture that showed it, is pressed as itself, or a right click opens its menu; any other gesture there is refused before input |
extension MacFourVerbs {
    func actOnDock(_ target: String, verb: String, button: String?, holding: String?, attention: BurstAttention?,
                   turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        let items: [MacDockItems.Item]
        do { items = try MacDockItems.read(context: context) } catch {
            return MacFourVerbsReply(ok: false, text: error.reason + " Nothing was sent.",
                detail: ["error": .string(error.code), "effects": .string("none")])
        }
        let targets = items.enumerated().map { index, item in
            ActTarget(handle: "dock-\(index)", label: item.shown.title, kind: "button", ordinal: nil, enabled: true,
                      frame: item.shown.frame, actions: [kAXPressAction])
        }
        switch Self.resolve(target, among: targets, pressing: true) {
        case .hit(let hit) where Self.answers(target, hit):
            guard let index = targets.firstIndex(of: hit) else { break }
            return await pressDocked(items[index].shown, verb: verb, button: button, holding: holding, attention: attention, turn: turn, context: context)
        case .ambiguous(let candidates):
            return MacFourVerbsReply(ok: false,
                text: "More than one thing in the Dock answers to \"\(target)\": " + candidates.map(Self.name).joined(separator: ", ")
                    + ". Give the whole name, or point at the one you mean in a whole-desktop picture. Nothing was sent.",
                detail: ["error": .string("ambiguous"), "target": .string(target), "effects": .string("none")])
        case .hit, .none: break
        }
        return MacFourVerbsReply(ok: false,
            text: "Nothing in the Dock is called \"\(target)\". It holds: " + items.map(\.shown.title).joined(separator: " · ") + ". Nothing was sent.",
            detail: ["error": .string("no_match"), "target": .string(target), "effects": .string("none")])
    }

    func pressDocked(_ shown: MacImageCapture.Docked, verb: String, button: String?, holding: String?, attention: BurstAttention?,
                     receipt: [String: JSONValue] = [:], turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        guard let context = context.deliveringInput(toSystem: true) else {
            return MacFourVerbsReply(ok: false, text: "The Dock is outside that window. Nothing was sent.",
                detail: ["error": .string("outside_window"), "effects": .string("none"), "requested_events_emitted": .int(0)])
        }
        guard ["click", "double_click", "open"].contains(verb), holding == nil else {
            return MacFourVerbsReply(ok: false,
                text: "\"\(shown.title)\" is in the Dock, where click opens an item and right_click opens its menu, with no keys held. "
                    + "To open a file with an app, use mac.go. Nothing was sent.",
                detail: ["error": .string("dock_gesture"), "effects": .string("none"), "requested_events_emitted": .int(0)])
        }
        let menu = button == "right"
        let reply = await performObservedDispatch(
            action: "ax_act",
            body: ["dock": shown.json, "bundle_id": .string(MacDockItems.bundleIdentifier), "require_front": .bool(true),
                   "action": .string(menu ? kAXShowMenuAction : kAXPressAction)],
            description: (menu ? "Right-clicked" : "Clicked") + " \"\(shown.title)\" in the Dock.",
            before: nil,
            target: shown.title,
            verb: menu ? "right_click" : verb,
            attention: attention
        , turn: turn, context: context)
        return MacFourVerbsReply(ok: reply.ok, text: reply.text, detail: reply.detail.merging(receipt) { _, new in new })
    }
}
