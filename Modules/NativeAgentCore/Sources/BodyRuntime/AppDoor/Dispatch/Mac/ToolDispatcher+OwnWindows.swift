import Foundation
import MacNerves
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatcher+OwnWindows.swift` | `ToolDispatcher`, `ownWindowPixels`: a look at NativeAgent itself pictures each place its windows stand on the screen, as the user sees them, with their names; it keeps no frame, so no act and no ring can aim at it |

extension ToolDispatcher {
    static func ownWindowPixels(turn: Turn, invocation: ChatToolInvocation, context: MacOperationContext, input: [String: JSONValue]) async -> JSONValue {
        await screenPixels(turn: turn, invocation: invocation, context: context, input: input) { source, sink in
            let asked = input["window"]?.trimmedString
            let sight = try await source.captureOwn(titled: asked, context: context)
            var lines: [String] = []
            var shown: [String] = []
            var missed: JSONValue?
            for place in sight.places {
                try Task.checkCancellation()
                let names = place.windows.isEmpty ? "a small window of mine" : place.windows.joined(separator: ", ")
                guard let image = place.shot.cgImage,
                      let picture = LocalToolImage.picture(image, points: max(place.shot.bounds.w, place.shot.bounds.h), within: sink.limit) else {
                    throw MacScreenCaptureFailure.encodeFailed
                }
                let delivered = LocalToolImage.deliver(picture, name: LocalToolImage.screenshotName(of: names, source: "own:" + names), sink: sink)
                if let result = delivered.objectValue, ToolResult(delivered).said("ok"), let id = result["name"]?.stringValue {
                    if result["image_pixels"] == .bool(true) { shown.append(id) }
                    lines.append("Picture \(id): \(names).")
                } else {
                    missed = delivered
                    lines.append("Not shown, \(names): " + (delivered.objectValue?["error"]?.stringValue ?? "the picture was not taken in."))
                }
            }
            try Task.checkCancellation()
            if let missed, shown.isEmpty { return missed }
            for (words, names) in [("Covered by other windows: ", sight.covered),
                                   ("Left out, since a key or sign-in may be open there: ", sight.entry),
                                   ("Open but not on the screen (put away while the HUD is up, minimized or on another Space): ", sight.away)] where !names.isEmpty {
                lines.append(words + names.joined(separator: ", ") + ".")
            }
            if lines.isEmpty { lines.append(asked.map { "No window of mine is called “\($0)”." } ?? "No window of mine is open.") }
            return try MacLook(text: ([sight.places.isEmpty ? "None of my windows \(asked == nil ? "is" : "by that name is") in view on the user's screen now."
                    : "My windows as the user sees them now, with what is over and behind them."] + lines
                + ["Only to look at: the controls here are the user's, and mac.act and mac.point can't aim at these. "
                    + "page.screenshot draws a page and pane.look a pane apart from the screen."]).joined(separator: "\n"),
                name: shown.first, imagePixels: shown.isEmpty ? nil : true, partial: missed == nil ? nil : true).answer(status: "ok")
        }
    }
}
