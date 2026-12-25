import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacFourVerbs+Choices.swift` | `MacFourVerbs`: the things one name fits, each told apart by the nearest text only its own row, section or caption holds, and named by its handle, which stays that thing when a list moves |

extension MacFourVerbs {
    static func choices(_ candidates: [ActTarget], in sighting: Sighting) -> (text: String, detail: JSONValue, guidance: String) {
        let beside = surroundings(of: candidates, in: sighting)
        let text = zip(candidates, beside).map { candidate, within -> String in
            let called = candidate.isPlaced ? recoveryName(candidate) : name(candidate)
            let place = within.map { " with \"\($0)\"" } ?? ""
            return "\(called) (\(candidate.kind))\(place)" + (candidate.isPlaced ? "" : " [handle \(candidate.handle)]")
        }.joined(separator: ", ")
        let detail = zip(candidates, beside).map { candidate, within -> JSONValue in
            var row: [String: JSONValue] = [
                "role": .string(candidate.kind),
                "label": candidate.label.map(JSONValue.string) ?? .null,
                "beside": within.map(JSONValue.string) ?? .null,
                "position": candidate.frame.map {
                    .object(["x": .double($0.x), "y": .double($0.y), "width": .double($0.w), "height": .double($0.h)])
                } ?? .null,
            ]
            if candidate.isPlaced {
                row["target"] = .string(candidate.ordinal.map { "row \($0)" }
                    ?? candidate.roleOrdinal.map { "\(candidate.kind) \($0)" } ?? candidate.label ?? candidate.kind)
            } else {
                row["target"] = .string(candidate.handle)
                row["handle"] = .string(candidate.handle)
                row["frame_id"] = .string(sighting.frameId)
            }
            return .object(row)
        }
        let guidance = candidates.contains { !$0.isPlaced }
            ? " A handle, given with frame_id \(sighting.frameId), or as the target of a drag, stays that thing when the list moves." : ""
        return (text, .array(detail), guidance)
    }

    private static func surroundings(of candidates: [ActTarget], in sighting: Sighting) -> [String?] {
        let readouts = (sighting.percept?.readouts ?? []).filter { $0.role != "AXValueIndicator" }
            .compactMap { row in row.displayText.map { (path: row.path, text: $0) } }
        let labels = sighting.targets.compactMap { target -> (path: [Int], text: String)? in
            guard !target.secret, !isScrollBarPart(target), let path = target.sourceAXPath, let label = target.label else { return nil }
            return (path, label)
        }
        let placed = candidates.enumerated().compactMap { index, candidate in candidate.sourceAXPath.map { (index: index, path: $0) } }
        var beside: [String?] = Array(repeating: nil, count: candidates.count)
        let named = (readouts + labels).sorted { $0.path.lexicographicallyPrecedes($1.path) }
        let nearest = MacOwnWords.nearest(to: placed.map { ($0.path, candidates[$0.index].label) }, inPathOrder: named)
        for (member, words) in zip(placed, nearest) {
            beside[member.index] = words.map { $0.count > 80 ? String($0.prefix(80)) + "…" : $0 }
        }
        return beside
    }

    func ambiguousPhysical(_ target: String, candidates: [ActTarget], in sighting: Sighting) -> MacFourVerbsReply {
        let listed = Self.choices(candidates, in: sighting)
        return MacFourVerbsReply(
            ok: false,
            text: "More than one thing matches \"\(target)\": \(listed.text). Which one? I haven't touched anything."
                + listed.guidance + "\n" + sighting.render,
            detail: ["error": .string("ambiguous"), "target": .string(target), "effects": .string("none"), "candidates": listed.detail]
        )
    }

    static func inexact(_ target: String, candidate: ActTarget, in sighting: Sighting, elsewhere: String) -> MacFourVerbsReply {
        let listed = choices(sighting.targets.filter { $0 == candidate || containsName(askedName(target), $0) }, in: sighting)
        return MacFourVerbsReply(
            ok: false,
            text: "Nothing here is named exactly \"\(target)\"; it is only part of " + listed.text
                + ". Name the one you mean exactly. I haven't touched anything." + elsewhere + listed.guidance + "\n" + sighting.render,
            detail: ["error": .string("inexact_name"), "target": .string(target), "effects": .string("none"), "candidates": listed.detail]
        )
    }
}
