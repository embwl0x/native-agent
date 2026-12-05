import Foundation
import NativeAgentCore
import PersistenceCore

// Blueprint: | `MacFourVerbs+AppMap.swift` | `MacFourVerbs`: Verified chrome maps and control-scoped pointer evidence; fresh identity remains required |

extension MacFourVerbs {
    static func appMapFailure(_ error: Error, after reply: MacFourVerbsReply? = nil) -> MacFourVerbsReply {
        var detail = reply?.detail ?? ["effects": .string("none")]
        detail["app_map_error"] = .string(error.localizedDescription)
        detail["app_map_saved"] = .bool(false)
        return MacFourVerbsReply(ok: reply?.ok ?? false,
            text: (reply.map { $0.text + "\n" } ?? "") + "App-map learning failed: " + error.localizedDescription,
            detail: detail)
    }

    /// Controls, never content: a row or a field's label can be someone's file name, subject line or typed text.
    static let mappableKinds: Set<String> = [
        "button", "menu", "popup", "checkbox", "radio", "tab", "menu item", "disclosure", "stepper", "slider",
    ]

    static func mapName(_ target: String) -> String? {
        let whole = normalize(target)
        guard !whole.isEmpty, labeledOrdinalAddress(in: target) == nil,
              stripWithinTargetAimQualifier(target) == whole else { return nil }
        if !isExactOnlyName(normalize(stripRoleWords(target))), ordinalAddress(in: target) != nil { return nil }
        return whole
    }

    func rememberVerified(_ target: String, _ candidate: ActTarget, in sighting: Sighting, turn: Turn, context: MacOperationContext) async throws {
        guard let bundle = sighting.bundleIdentifier, let window = sighting.windowKind,
              let asked = Self.mapName(target), let path = candidate.sourceAXPath, !path.isEmpty,
              let label = candidate.label, !label.isEmpty,
              !candidate.isSupplemental, !candidate.regionOnly, !candidate.physicalOnly,
              Self.mappableKinds.contains(candidate.kind),
              // Use the actual label because a focus alias or ordinal is not a stable control name.
              Self.answers(target, ActTarget(handle: candidate.handle, label: label, kind: candidate.kind,
                                             ordinal: nil, enabled: true)) else { return }
        let store = MacAppMapStore.shared
        // App chrome only. A label already vetted when it was first stored is not re-checked; a new one must be a stable system label or appear in the app's
        // own menu bar. Anything else could be content: not stored.
        if !(try await store.has(bundle: bundle, window: window, asked: asked, label: label)) {
            if !MacAppMaps.isStableSystemLabel(label) {
                guard await inMenuBar(label, app: sighting.appName, turn: turn, context: context) else { return }
            }
        }
        try await store.record(bundle: bundle, window: window, asked: asked, label: label,
                           kind: candidate.kind, path: path)
    }

    private static func pressControl(_ pressed: ActTarget, in sighting: Sighting) -> String? {
        guard let window = sighting.windowKind, let path = pressed.sourceAXPath, !path.isEmpty,
              let label = pressed.label, !label.isEmpty, mappableKinds.contains(pressed.kind),
              !pressed.isSupplemental, !pressed.regionOnly, !pressed.physicalOnly else { return nil }
        return CausalTransitionEvidence.opaqueIdentity(
            [window, pressed.kind, normalize(label), path.map(String.init).joined(separator: ".")].joined(separator: "\u{0}"))
    }

    /// A hypothesis for this control, never an exclusive capability claim.
    func pressesByPointer(_ pressed: ActTarget, in sighting: Sighting) async throws -> Bool {
        guard let bundle = sighting.bundleIdentifier,
              let control = Self.pressControl(pressed, in: sighting) else { return false }
        return try await MacAppMapStore.shared.pressRoute(bundle: bundle, control: control)?.suggestsPointer == true
    }

    func learnRoute(pointerTarget: String?, pressed: ActTarget, reply: MacFourVerbsReply, in sighting: Sighting) async throws {
        guard let bundle = sighting.bundleIdentifier, let window = sighting.windowKind,
              let label = pressed.label, let control = Self.pressControl(pressed, in: sighting) else { return }
        let store = MacAppMapStore.shared
        let verification = Self.string(reply.detail["verification"])
        let outcome = reply.ok && verification == MotorVerificationState.satisfied.rawValue
            && Self.string(reply.detail["verification_scope"]) != MacActClosedLoop.ActClassification.readoutOnlyScope
            ? "satisfied" : verification == MotorVerificationState.failed.rawValue ? "failed" : "unverified"
        let asked = pointerTarget.flatMap(Self.mapName)
        let refresh = asked != nil && outcome == "satisfied" && reply.detail["verification_scope"] == .string("declared_effect")
        let stable = MacAppMaps.isStableSystemLabel(label)
        if refresh || !stable {
            let entries = try await store.entries(bundle: bundle, window: window)
                .filter { $0.label == label && $0.kind == pressed.kind }
            if refresh, let asked, let path = pressed.sourceAXPath,
               let known = entries.first(where: { $0.asked == asked }), known.path != path {
                try await store.record(bundle: bundle, window: window, asked: asked, label: label, kind: pressed.kind, path: path)
            } else if !stable, !entries.contains(where: { $0.path == pressed.sourceAXPath }) {
                return
            }
        }
        try await store.recordPress(bundle: bundle, control: control, pointer: pointerTarget != nil, outcome: outcome)
    }

    /// Read only the menu bar for chrome identity; a window walk could mistake user content for a stable app label.
    private func inMenuBar(_ label: String, app: String?, turn: Turn, context: MacOperationContext) async -> Bool {
        guard let app else { return false }
        guard let result = try? await host.dispatch(action: "menu", body: [
            "find": .string(label), "app": .string(app),
        ], turn: turn, context: context), result.ok else { return false }
        let wanted = Self.normalize(label)
        return Self.array(Self.object(result.output)["found"]).contains { row in
            guard let path = Self.string(Self.object(row)["path"]),
                  let last = MacMenuBar.components(path).last else { return false }
            return Self.normalize(last) == wanted
        }
    }

    /// The fresh read has no match for `target`. A remembered control is used only when the live element at its path still is that control. Two or more
    /// remembered controls answering is a question, never a pick.
    func mapResolve(_ target: String, in sighting: Sighting) async throws -> Resolution? {
        guard let bundle = sighting.bundleIdentifier, let window = sighting.windowKind,
              let asked = Self.mapName(target) else { return nil }
        let bare = Self.normalize(Self.stripRoleWords(target))
        // A role named in the request ("Save menu item") binds: a remembered Save BUTTON does not answer it.
        let namedKind = Self.trailingRoleQualifier(in: target)?.kind ?? Self.roleHint(in: target)
        let store = MacAppMapStore.shared
        let entries = try await store.entries(bundle: bundle, window: window)
            .filter { ($0.asked == asked || Self.normalize($0.label) == bare)
                && (namedKind == nil || $0.kind == namedKind) }
        let live = sighting.targets
        var verified: [ActTarget] = []
        for entry in entries {
            guard let element = live.first(where: { $0.sourceAXPath == entry.path && !$0.isSupplemental }),
                  !element.regionOnly else { continue }
            if element.kind == entry.kind {
                let label = Self.normalize(element.label ?? "")
                guard !label.isEmpty else { continue }
                if label == Self.normalize(entry.label) {
                    if Self.answers(target, element), !verified.contains(where: { $0.sourceAXPath == element.sourceAXPath }) {
                        verified.append(element)
                    }
                    continue
                }
                guard let observed = sighting.percept?.affordances.first(where: { $0.handle == element.handle })?.displayLabel,
                      Self.normalize(observed) == label else { continue }
            }
            try await store.evict(bundle: bundle, window: window, path: entry.path, kind: entry.kind, label: entry.label)
        }
        if verified.count > 1 { return .ambiguous(verified) }
        return verified.first.map { .hit($0) }
    }

}
