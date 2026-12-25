import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacCrossAppDrag.swift` | A drag's destination words: what the named app holds, a password field on the way, and a point with no open ground |

public enum MacCrossAppDrag {

    public static var secureCrossingReason: String { MacActClosedLoop.secureFieldReason }

    public static var secureKind: String { MacScreenRender.kindName(role: "AXSecureTextField") }

    public static func isSecureKind(_ kind: String) -> Bool { kind == secureKind }

    public static func destinationIsSecureWords(destination: String) -> String {
        "\(destination) is a password field. I don't drop anything into a credential box — that one "
            + "is yours to fill. I haven't sent input."
    }

    public static func pathCrossesSecureWords(destinationApp: String) -> String {
        "The straight line this drag would travel passes over a password field on the way to "
            + "\(destinationApp), and a drag that crosses one can spring it open or drop into it. "
            + "I haven't sent input. Move the windows apart, or close that "
            + "field, and ask me again."
    }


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
        return line + " I haven't sent input."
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
            + ". Which one? I haven't sent input."
    }

    public static let destinationNoPointReason = "destination_has_no_physical_point"

    public static func destinationNoPointWords(
        _ destination: String,
        in app: String
    ) -> String {
        "\(app)'s front window names \"\(destination)\" but publishes no safe point on it, so there "
            + "is nowhere for me to let go. I haven't sent input."
    }

    public static let destinationObstructedReason = "destination_point_obstructed"

    public static func destinationObstructedWords(in app: String) -> String {
        "The point I would drop on in \(app)'s front window is covered by something in front of it, "
            + "so I haven't sent input. Move the obstruction, or name a clear "
            + "part of that window, and ask me again."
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
