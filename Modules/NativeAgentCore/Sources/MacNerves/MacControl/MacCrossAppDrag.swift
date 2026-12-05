import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacCrossAppDrag.swift` | Match drag destinations and project release and obstruction evidence |

public enum MacCrossAppDrag {

    public struct Raise: Sendable, Equatable {
        public let needed: Bool
        public let reason: String
        public let words: String

        public init(needed: Bool, reason: String, words: String) {
            self.needed = needed
            self.reason = reason
            self.words = words
        }
    }

    public static let raiseReasonAlreadyFront = "destination_already_frontmost"
    public static let raiseReasonDropNeedsWindow = "drop_needs_destination_window_in_front"

    public static func raise(destinationApp: String, destinationIsFront: Bool) -> Raise {
        guard !destinationIsFront else {
            return Raise(
                needed: false,
                reason: raiseReasonAlreadyFront,
                words: "\(destinationApp) was already in front, so nothing was raised and focus did not move."
            )
        }
        return Raise(
            needed: true,
            reason: raiseReasonDropNeedsWindow,
            words: "I brought \(destinationApp) to the front for the drop — a window that is behind "
                + "another one cannot receive what is dropped on it — so that is why focus moved."
        )
    }


    /// The union of read target frames is only a lower bound on window coverage. Use the anchored window frame first; the union may refuse a drag but never aim
    /// one.
    public static func bounds(of frames: [MacAXFrame]) -> MacAXFrame? {
        let usable = frames.filter {
            $0.x.isFinite && $0.y.isFinite && $0.w.isFinite && $0.h.isFinite && $0.w > 0 && $0.h > 0
        }
        guard let first = usable.first else { return nil }
        var minX = first.x, minY = first.y
        var maxX = first.x + first.w, maxY = first.y + first.h
        for frame in usable.dropFirst() {
            minX = min(minX, frame.x)
            minY = min(minY, frame.y)
            maxX = max(maxX, frame.x + frame.w)
            maxY = max(maxY, frame.y + frame.h)
        }
        return MacAXFrame(x: minX, y: minY, w: maxX - minX, h: maxY - minY)
    }

    public static let coveredSourceReason = "raise_would_cover_the_source"

    /// Refuse only known coverage of the pickup point; unknown bounds alone cannot establish obstruction. The post-act look still reports effects.
    public static func raiseWouldCoverSource(
        _ source: MacPointerPosition,
        destinationBounds: MacAXFrame?
    ) -> Bool {
        guard let destinationBounds else { return false }
        return source.isInside(destinationBounds)
    }

    public static func coverageBounds(
        windowFrame: MacAXFrame?,
        targetFrames: [MacAXFrame]
    ) -> MacAXFrame? {
        windowFrame ?? bounds(of: targetFrames)
    }

    public static let coveredSourceAfterRaiseReason = "raise_covered_the_source"

    public static func coveredSourceAfterRaiseWords(
        source: String,
        destinationApp: String
    ) -> String {
        """
            Bringing \(destinationApp) forward covered \(source), so dragging stopped. Focus moved; no input was sent or drag performed. Move the windows so \
            both are visible before continuing.
            """
    }

    public static let destinationMovedReason = "destination_moved_during_raise"

    public static func destinationMovedWords(
        _ destination: String,
        in app: String
    ) -> String {
        "After I brought \(app) forward, \"\(destination)\" was no longer where it had been in that "
            + "window, so I did not drag onto a point I could no longer vouch for. Focus moved; no "
            + "input was sent."
    }

    public static func coveredSourceWords(
        source: String,
        destinationApp: String
    ) -> String {
        "\(destinationApp)'s window sits over \(source), so bringing it forward would cover the very "
            + "thing I have to pick up — and I would press the mouse down on \(destinationApp) instead. "
            + "I haven't raised anything or sent input. Move the windows so both are visible at once "
            + "and ask me again."
    }


    public static var secureCrossingReason: String { MacActClosedLoop.secureFieldReason }

    public static var secureKind: String { MacScreenRender.kindName(role: "AXSecureTextField") }

    public static func isSecureKind(_ kind: String) -> Bool { kind == secureKind }

    static func effectsSoFar(raised app: String?) -> String {
        app.map { "I brought \($0) to the front; I sent no input." } ?? "I haven't raised anything or sent input."
    }

    public static func destinationIsSecureWords(destination: String, raised: String? = nil) -> String {
        "\(destination) is a password field. I don't drop anything into a credential box — that one "
            + "is yours to fill. " + effectsSoFar(raised: raised)
    }

    public static func pathCrossesSecureWords(destinationApp: String, raised: String? = nil) -> String {
        "The straight line this drag would travel passes over a password field on the way to "
            + "\(destinationApp), and a drag that crosses one can spring it open or drop into it. "
            + effectsSoFar(raised: raised) + " Move the windows apart, or close that "
            + "field, and ask me again."
    }


    // Cross-app refusals may name the app/window and a capped names-only disambiguation list. They must not disclose the background render, values, readouts or
    // frames.

    public static let maxDisclosedNames = 5
    public static let maxDisclosedNameChars = 60

    public static func disclosableNames(_ names: [String]) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for raw in names {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let cut = trimmed.count > maxDisclosedNameChars
                ? String(trimmed.prefix(maxDisclosedNameChars)) + "…"
                : trimmed
            guard seen.insert(cut).inserted else { continue }
            out.append(cut)
            if out.count >= maxDisclosedNames { break }
        }
        return out
    }

    public static let unresolvedDestinationReason = "destination_not_in_named_app"

    public static func unresolvedDestinationWords(
        _ destination: String,
        in app: String,
        nearest: [String]
    ) -> String {
        var line = "Nothing in \(app)'s front window is called \"\(destination)\"."
        let names = disclosableNames(nearest)
        if !names.isEmpty {
            line += " Things there I could have dropped onto include: "
                + names.joined(separator: " · ") + "."
        }
        return line + " I haven't raised anything or sent input."
    }

    public static let ambiguousDestinationReason = "destination_ambiguous_in_named_app"

    public static func ambiguousDestinationWords(
        _ destination: String,
        in app: String,
        candidates: [String]
    ) -> String {
        let names = disclosableNames(candidates)
        return "More than one thing in \(app)'s front window matches \"\(destination)\": "
            + names.joined(separator: ", ")
            + ". Which one? I haven't raised anything or sent input."
    }

    public static let destinationNoPointReason = "destination_has_no_physical_point"

    public static func destinationNoPointWords(
        _ destination: String,
        in app: String
    ) -> String {
        "\(app)'s front window names \"\(destination)\" but publishes no safe point on it, so there "
            + "is nowhere for me to let go. I haven't raised anything or sent input."
    }

    public static let destinationObstructedReason = "destination_point_obstructed"

    public static func destinationObstructedWords(in app: String) -> String {
        "The point I would drop on in \(app)'s front window is covered by something in front of it, "
            + "so I haven't raised anything or sent input. Move the obstruction, or name a clear "
            + "part of that window, and ask me again."
    }

    public static let raiseFailedReason = "destination_raise_failed"

    public static func raiseFailedWords(_ app: String, because reason: String?) -> String {
        "I couldn't bring \(app) forward"
            + (reason.map { ": \($0)" } ?? "")
            + ", so I didn't start the drag. Nothing was picked up."
    }

    public static let verbNotDraggableReason = "to_app_needs_drag"

    public static func verbNotDraggableWords(_ verb: String) -> String {
        "`to_app` names the app the DROP lands in, so it only means anything on a drag — not on "
            + "\(verb). Say drag, with `to` naming what to drop onto, or drop `to_app`."
    }

    public static let missingDestinationReason = "to_app_needs_to"

    public static func missingDestinationWords(_ app: String) -> String {
        "You told me which app to drop into (\(app)) but not what to drop onto. Name the thing in "
            + "\(app)'s window with `to`."
    }
}
