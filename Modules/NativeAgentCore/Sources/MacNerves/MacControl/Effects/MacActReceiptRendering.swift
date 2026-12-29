import Foundation
import PersistenceCore
import DeskCore
// Blueprint: | `MacActReceiptRendering.swift` | Acted controls, readouts and effect changes, with dense receipts limited to the focus container and its first ten children |

enum MacActReceiptRendering {
    static func actedReadout(
        diff: MacActClosedLoop.EffectDiff,
        after: MacLookPercept
    ) -> MacLookReadout? {
        func lookup(path: [Int], role: String) -> MacLookReadout? {
            after.readouts.first { $0.path == path && $0.role == role }
        }
        if let changed = diff.readoutsChanged.first,
           let readout = lookup(path: changed.path, role: changed.role) {
            return readout
        }
        if let added = diff.readoutsAdded.first,
           let readout = lookup(path: added.path, role: added.role) {
            return readout
        }
        return nil
    }

    static func actedElementJSON(
        _ target: MacAXActTarget,
        redactingValue: Bool,
        labelJSON: JSONValue? = nil,
        valueJSON: JSONValue? = nil
    ) -> JSONValue {
        var object: [String: JSONValue] = ["role": .string(target.role)]
        object["label"] = labelJSON ?? (target.title ?? target.value).map {
            MacScreenViewTextRedaction.redactedLegendString($0, valueChars: MacAXLimits.hardValueChars)
        } ?? .null
        if redactingValue {
            object["value"] = target.value.map { MacInjectionResultRedaction.redactedSecret($0) } ?? .null
        } else if let valueJSON {
            object["value"] = valueJSON
        } else {
            object["value"] = target.value.map {
                MacScreenViewTextRedaction.redactedLegendString(
                    $0,
                    valueChars: MacAXLimits.hardValueChars,
                    under: target.title
                )
            } ?? .null
        }
        object["enabled"] = target.enabled.map(JSONValue.bool) ?? .null
        return .object(object)
    }

    static func denseEffectSummaryJSON(
        diff: MacActClosedLoop.EffectDiff,
        after: MacLookPercept,
        snapshot: MacAXTreeSnapshot
    ) -> JSONValue {
        func census(_ byRole: [String: Int]) -> JSONValue {
            .object(byRole.mapValues { .int(Int64($0)) })
        }
        var summary: [String: JSONValue] = [
            "added_by_role": census(diff.addedByRole),
            "removed_by_role": census(diff.removedByRole),
        ]
        if let focusPath = after.focus?.path, !focusPath.isEmpty {
            let containerPath = Array(focusPath.dropLast())
            var container: MacAXNode?
            var children: [MacAXNode] = []
            var childCount = 0
            var lastByPath: [[Int]: Int] = [:]
            for (index, node) in snapshot.nodes.enumerated() {
                if node.path == containerPath {
                    if container == nil { container = node }
                } else if node.path.count == focusPath.count, node.path.starts(with: containerPath) {
                    childCount += 1
                    if childCount <= 10 { children.append(node) }
                    else if lastByPath[node.path] == nil { continue }
                } else { continue }
                lastByPath[node.path] = index
            }
            lazy var captions = MacScreenViewTextRedaction.nodeSecretContext(snapshot.nodes)
            func text(_ index: Int?, raw: String) -> JSONValue {
                guard let index else { return MacInjectionResultRedaction.redactedSecret(raw) }
                let node = snapshot.nodes[index]
                let limit = MacPerceptionCompiler.affordanceValueChars
                if let title = node.attributes.title {
                    return MacScreenViewTextRedaction.redactedLegendString(title, valueChars: limit, caption: captions.caption(for: title, of: node))
                }
                return MacScreenViewTextRedaction.redactedNodeValue(node.attributes, valueChars: limit, caption: captions.caption(at: node.path))
                    ?? MacInjectionResultRedaction.redactedSecret(raw)
            }
            let block: [String: JSONValue] = [
                "role": container.map { .string($0.attributes.role) } ?? .null,
                "child_count": .int(Int64(childCount)),
                "path": .array(containerPath.map { .int(Int64($0)) }),
                "label": container?.attributes.title.map { text(lastByPath[containerPath], raw: $0) } ?? .null,
                "first_children": .array(children.map { child in
                    guard let raw = child.attributes.title ?? child.attributes.value else { return .string(child.attributes.role) }
                    return text(lastByPath[child.path], raw: raw)
                }),
            ]
            summary["new_focus_container"] = .object(block)
        }
        return .object(summary)
    }

    static func effectDiffJSON(
        _ diff: MacActClosedLoop.EffectDiff,
        valueChars: Int
    ) -> [String: JSONValue] {
        var out: [String: JSONValue] = [
            "affordances_added": .array(diff.added.prefix(MacActClosedLoop.maxDiffRows).map { $0.toJSON(valueChars: valueChars) }),
            "affordances_removed": .array(diff.removed.prefix(MacActClosedLoop.maxDiffRows).map { entry in
                .object([
                    "handle": .string(entry.handle),
                    "role": .string(entry.role),
                    "label": entry.labelJSON ?? entry.label.map {
                        MacScreenViewTextRedaction.redactedLegendString($0, valueChars: valueChars)
                    } ?? .null,
                ])
            }),
            "changed": .array(diff.changed.prefix(MacActClosedLoop.maxDiffRows).map { $0.toJSON(valueChars: valueChars) }),
            "affordances_added_total": .int(Int64(diff.addedTotal)),
            "affordances_removed_total": .int(Int64(diff.removedTotal)),
            "changed_total": .int(Int64(diff.changedTotal)),
            "focus_changed": .bool(diff.focusChanged),
            "window_changed": .bool(diff.windowChanged),
            "change_reasons": .array(diff.changeReasons.map { .string($0) }),
            "diff_comparable": .bool(diff.diffComparable),
            "readouts_changed": .array(diff.readoutsChanged.prefix(MacActClosedLoop.maxDiffRows).map { $0.toJSON() }),
            "readouts_changed_total": .int(Int64(diff.readoutsChangedTotal)),
            "readouts_added_total": .int(Int64(diff.readoutsAddedTotal)),
            "readouts_removed_total": .int(Int64(diff.readoutsRemovedTotal)),
            "readouts_added": .array(diff.readoutsAdded.prefix(MacActClosedLoop.maxDiffRows).map { $0.toJSON(valueChars: valueChars) }),
            "readouts_removed": .array(diff.readoutsRemoved.prefix(MacActClosedLoop.maxDiffRows).map { $0.toJSON(valueChars: valueChars) }),
        ]
        if let reason = diff.diffIncomparableReason {
            let rows = diff.readoutTurnoverComparable ? "affordance" : "affordance and readout"
            out["diff_incomparable_reason"] = .string(reason)
            out["diff_incomparable_note"] = .string(
                "The \(rows) addition and removal rows show observations from separate compiles. "
                + "Evidence of turnover requires comparable coverage."
            )
        }
        if diff.focusChanged {
            var focus: [String: JSONValue] = [:]
            focus["handle"] = diff.focusHandleAfter.map { .string($0) } ?? .null
            focus["role"] = diff.focusRoleAfter.map { .string($0) } ?? .null
            focus["label"] = diff.focusLabelJSONAfter ?? diff.focusLabelAfter.map {
                MacScreenViewTextRedaction.redactedLegendString($0, valueChars: valueChars)
            } ?? .null
            out["focus_changed_to"] = .object(focus)
        }
        if diff.modalAppeared || diff.modalDisappeared {
            out["modal"] = .object([
                "appeared": .bool(diff.modalAppeared),
                "disappeared": .bool(diff.modalDisappeared),
                "label": diff.modalLabelAfter.map {
                    MacScreenViewTextRedaction.redactedLegendString($0, valueChars: valueChars)
                } ?? .null,
            ])
        }
        if diff.windowTitleChanged {
            out["window_title"] = diff.windowTitleAfter.map {
                MacScreenViewTextRedaction.redactedLegendString($0, valueChars: valueChars)
            } ?? .null
        }
        return out
    }

}
