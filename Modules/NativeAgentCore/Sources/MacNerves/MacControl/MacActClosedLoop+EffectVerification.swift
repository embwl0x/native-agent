import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacActClosedLoop+EffectVerification.swift` | Compare intended effects and adjudicate checked action evidence |

extension MacActClosedLoop {
    /// Finder retitles to the destination folder, permitting direct label/title comparison. Nil means uncheckable; only structural evidence can then establish
    /// arrival.
    public static func destinationMatchesIntent(
        title: String?,
        intendedTarget: String?
    ) -> Bool? {
        guard let intendedTarget, let title else { return nil }
        let want = TextNormalization.trimmedLowercased(intendedTarget)
        let got = TextNormalization.trimmedLowercased(title)
        guard !want.isEmpty, !got.isEmpty else { return nil }
        // Navigation labels match exactly; a substring such as Doc in Documents cannot prove the destination.
        return got == want
    }


    /// Navigation verbs require a surface transition; notifications alone show reaction. Dismissal uses its separate modal/removal evidence.
    public static let navigationVerbs: Set<MacActVerb> = [.open]

    public struct ActClassification: Sendable, Equatable {
        public let status: String
        public let reason: String?
        public let note: String?
        /// A press verified by a settled readout alone: enough to tell the agent it worked, never enough to teach or clear a press route.
        public let readoutOnly: Bool
        static let readoutOnlyScope = "readout_only"

        public init(status: String, reason: String? = nil, note: String? = nil, readoutOnly: Bool = false) {
            self.status = status
            self.reason = reason
            self.note = note
            self.readoutOnly = readoutOnly
        }

        var receipt: [String: JSONValue] {
            ["status": .string(status), "verified": .bool(status == "acted"),
             "verification": .string((status == "acted" ? MotorVerificationState.satisfied
                : status == "acted_mismatch" ? .failed : .unverified).rawValue),
             "status_reason": reason.map(JSONValue.string) ?? .null,
             "status_note": note.map(JSONValue.string) ?? .null,
             "verification_evidence": status == "acted" ? note.map(JSONValue.string) ?? .null : .null,
             "verification_scope": .string(readoutOnly ? Self.readoutOnlyScope : "declared_effect")]
        }
    }

    /// The act declares its effect before input. All routes use this judge; pixels and notification counts alone cannot satisfy a declaration.
    enum DeclaredEffect {
        case text(String?)
        case textDigest(String)
        case placement(MacSavePanelPlacement, String?)
        case selectAll
        case selected
        case state(String?)
        case focus
        case surface(String?)
        case dismissed
        case scroll
        case pointer
    }

    static func verify(
        _ effect: DeclaredEffect,
        value: @autoclosure () -> String? = nil, valueBefore: String? = nil,
        selection: @autoclosure () -> NSRange? = nil,
        selected: Bool? = nil, focused: @autoclosure () -> Bool? = nil,
        surfaceChanged: @autoclosure () -> Bool? = nil, dismissed: @autoclosure () -> Bool? = nil,
        processGone: @autoclosure () -> Bool = false,
        transition: @autoclosure () -> MacWindowSurface.Change? = nil, diff: EffectDiff? = nil,
        pointerOnTarget: @autoclosure () -> Bool? = nil, redactingText: Bool = false,
        press: (before: MacLookFrame, target: MacLookFrameEntry, settled: (ReadoutChange) -> Bool)? = nil,
        destinationJSON: JSONValue? = nil, windowTitleJSON: JSONValue? = nil
    ) -> ActClassification {
        let matches: Bool?
        let readback: String
        var readoutOnly = false
        var mismatch = "The declared effect differs from the target's accessibility state."
        var unobserved = "The input went out, but the declared effect could not be read back."
        var unobservedReason = "effect_unreadable"
        switch effect {
        case .textDigest(let expected):
            readback = "The complete AXValue matches the declared after condition."
            mismatch = "The complete AXValue does not match the declared after condition."
            unobserved = "The complete AXValue could not be read back for the declared after condition."
            unobservedReason = "after_predicate_unobserved"
            if !redactingText, let value = value(),
               !MacScreenViewBuilder.isSecretField(role: "AXTextField", subrole: nil, label: nil, value: value) {
                matches = SHA256Hex.of(utf8: value) == expected
                if matches == false { return ActClassification(status: "acted_mismatch", reason: "after_predicate_mismatch", note: mismatch) }
            } else { matches = nil }
        case .text(let expected):
            readback = "The complete AXValue matches the declared edit."
            // Canonical field masking makes the complete text unavailable, including short masked values and fields with no secure subrole.
            guard let expected, let value = value(),
                  !MacScreenViewBuilder.isSecretField(role: "AXTextField", subrole: nil, label: nil, value: value) else {
                return ActClassification(status: "acted_unobserved", reason: "effect_unreadable",
                    note: "The input went out, but the complete text value could not be read back.")
            }
            matches = value == expected
            if matches == false {
                let offset = zip(expected.utf16, value.utf16).prefix { $0 == $1 }.count
                func excerpt(_ text: String) -> String {
                    if redactingText { return "[redacted]" }
                    if case .object = MacScreenViewTextRedaction.redactedLegendString(
                        text, valueChars: MacAXLimits.hardValueChars) { return "[redacted]" }
                    let tail = String(decoding: Array(text.utf16.dropFirst(max(0, offset - 1)).prefix(40)), as: UTF16.self)
                    return receiptText(tail) ?? ""
                }
                // The field was read. Only a field that moved off its pre-typing value took the input (an app that capitalizes or curls quotes changed it);
                // unknown or unchanged is not evidence that anything landed.
                let quoted = """
                    typed \"\(excerpt(expected))\", it reads \"\(excerpt(value))\" (from UTF-16 offset \(offset); typed length \(expected.utf16.count), read \
                    length \(value.utf16.count))
                    """
                guard let valueBefore, value != valueBefore else {
                    return ActClassification(status: "acted_unobserved",
                        reason: valueBefore == nil ? "text_differs" : "text_unchanged",
                        note: valueBefore == nil
                            ? "The field reads differently from what was typed: \(quoted). Whether the input landed is unknown."
                            : "The field still reads what it read before typing: \(quoted). The input did not show up there.")
                }
                return ActClassification(status: "acted_changed", reason: "text_changed",
                    note: "The field took the input and now reads differently: \(quoted). Read what it says before typing again.")
            }
        case .placement(let placement, let directory):
            let wanted = URL(fileURLWithPath: placement.directory, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
            let actual = directory.flatMap(URL.init(string:))
            guard actual?.isFileURL == true, actual?.standardizedFileURL.resolvingSymlinksInPath() == wanted else {
                return ActClassification(status: directory == nil ? "acted_unobserved" : "acted_mismatch",
                    reason: "save_panel_placement_unverified", note: """
                        Directory URL reads \(receiptText(directory) ?? "unavailable"); expected \(receiptText(wanted.absoluteString) ?? "").
                        """)
            }
            return verify(.text(placement.name), value: value(), redactingText: redactingText)
        case .selectAll:
            let value = value(), selection = selection()
            readback = "AXSelectedTextRange covers the complete AXValue."
            matches = value.flatMap { value in selection.map { $0 == NSRange(location: 0, length: value.utf16.count) } }
            if matches == false, let selection, let value {
                return ActClassification(status: "acted_mismatch", reason: "selection_mismatch",
                    note: "AXSelectedTextRange is \(selection.location):\(selection.length); expected 0:\(value.utf16.count).")
            }
        case .selected:
            readback = "The target reads AXSelected:true."
            matches = selected
            if selected == false {
                return ActClassification(status: "acted_mismatch", reason: "selection_mismatch",
                    note: "The target reads AXSelected:false; expected true.")
            }
        case .state(let expected):
            let value = value()
            readback = "The target's AXValue matches the declared state."
            matches = expected.flatMap { expected in value.map { $0 == expected } }
            if matches == false, let expected, let value {
                return ActClassification(status: "acted_mismatch", reason: "state_mismatch",
                    note: "AXValue reads \"\(receiptText(value) ?? "")\"; expected \"\(receiptText(expected) ?? "")\".")
            }
        case .focus:
            readback = "The target owns accessibility focus in its process and window."
            mismatch = "The target does not own accessibility focus in its process and window."
            matches = focused()
        case .surface(let destination):
            if let change = transition() { return .init(status: "acted", note: change.rawValue) }
            if processGone() { return .init(status: "acted", note: "The target app is no longer running.") }
            if diff?.modalAppeared == true { return .init(status: "acted", note: "A modal appeared on the target window.") }
            if diff?.modalDisappeared == true { return .init(status: "acted", note: "The modal containing the pressed control closed.") }
            let surfaceChanged = surfaceChanged()
            readback = surfaceChanged == true ? "A window opened in the target app."
                : press != nil ? "The pressed control's own accessibility content changed."
                : "The target's accessibility surface changed."
            mismatch = "The target's AX surface is unchanged; a surface transition was expected."
            // Notifications wake the read; only the owning process's window inventory or its modal readback establishes the declared effect. Confirmed creation
            // satisfies the declaration even when the pressed control's subtree in the existing surface is unchanged.
            if surfaceChanged == true {
                matches = true
            } else if let press, !Self.positionRoles.contains(press.target.role), let valueBefore, let after = value(), after != valueBefore {
                matches = true
            } else if let press, let diff {
                let evidence = pressEvidence(diff, before: press.before, pressed: press.target,
                                             settled: press.settled)
                readoutOnly = evidence.readoutOnly
                matches = evidence.consequence ? true : nil
                // What changed elsewhere was read, so the verdict says that instead of "unreadable".
                if !evidence.consequence, diff.readoutsChanged.contains(where: { !Self.positionRoles.contains($0.role) }) {
                    unobservedReason = "changed_elsewhere"
                    unobserved = """
                        The press went out and readouts in the window changed after it (readouts_changed), outside the pressed control, so the \
                        change is not proven to be the press's.
                        """
                }
            } else if let diff {
                if diff.windowTitleChanged, let destination,
                   destinationMatchesIntent(title: diff.windowTitleAfter, intendedTarget: destination) == false {
                    return ActClassification(status: "acted_mismatch", reason: "destination_mismatch",
                        note: """
                            The window reads \"\(receiptText(diff.windowTitleAfter, redacted: windowTitleJSON) ?? "")\"; expected destination \
                            \"\(receiptText(destination, redacted: destinationJSON) ?? "")\".
                            """)
                }
                // Without press evidence an unchanged surface cannot tell an ignored press from one that changed nothing (All Clear on a clear calculator):
                // that is unobserved, never a mismatch. Only a contradiction (the destination above) is a mismatch.
                matches = diff.navigated ? true : nil
                if !diff.navigated, diff.diffComparable {
                    unobserved = """
                        The press went out; the target's accessibility surface reads the same, which cannot tell an ignored press from one that changed \
                        nothing.
                        """
                }
            } else { matches = nil }
        case .dismissed:
            if let change = transition(), change != .attached { return .init(status: "acted", note: change.rawValue) }
            let dismissed = dismissed(), processGone = processGone()
            readback = "The target window or modal is no longer present in its process."
            mismatch = "The target window or modal is still present; dismissal was expected."
            matches = processGone || dismissed == true || diff?.modalDisappeared == true
                ? true : dismissed
        case .scroll:
            readback = "The target's accessibility scroll state changed."
            mismatch = "The scroll bar reads the same position; a scroll position change was expected."
            // Apps report the position on the bar or on its thumb, as a control or as a readout: any of them moving is the scroll.
            let scrollRoles: Set<String> = ["AXScrollBar", "AXValueIndicator"]
            let control = diff?.changed.first { scrollRoles.contains($0.role) }.flatMap { row in
                row.beforeValue.flatMap { before in row.afterValue.map { $0 != before } }
            }
            let readout = diff?.readoutsChanged.first { scrollRoles.contains($0.role) }.flatMap { row in
                row.beforeText.flatMap { before in row.afterText.map { $0 != before } }
            }
            matches = control == true || readout == true ? true : control ?? readout
        case .pointer:
            readback = "The system pointer is inside the target's freshly observed bounds."
            mismatch = "The system pointer is outside the target's freshly observed bounds."
            matches = pointerOnTarget()
        }
        return ActClassification(
            status: matches.map { $0 ? "acted" : "acted_mismatch" } ?? "acted_unobserved",
            reason: matches.map { $0 ? nil : "effect_mismatch" } ?? unobservedReason,
            note: matches.map { $0 ? readback : mismatch } ?? unobserved,
            readoutOnly: readoutOnly
        )
    }

    static func receiptText(_ raw: String?, redacted: JSONValue? = nil) -> String? {
        guard let raw else { return nil }
        let value = redacted ?? MacScreenViewTextRedaction.redactedLegendString(
            raw, valueChars: MacAXLimits.hardValueChars
        )
        if case .string(let text) = value { return text }
        return "[redacted]"
    }
}
