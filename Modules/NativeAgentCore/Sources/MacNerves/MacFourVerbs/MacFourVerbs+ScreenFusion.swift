import ApplicationServices
import Foundation
import CoreGraphics
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `MacFourVerbs+ScreenFusion.swift` | Call-local AX/pixel fusion binds window identity, targets and read gaps; empty looks grant no act window; `sight` runs in stages over one call's `SightState`, and publishes nothing of a window that left meanwhile: it sets that read aside and reads what stands, or says there is no window to see when the same one comes back; what a look records is recorded once its window has passed; its reading names the app's other titled windows and which of them the agent opened |

extension MacFourVerbs {
    @concurrent func sight(part: String?, app: String? = nil, pid: Int32? = nil, window: String? = nil, seek: String? = nil,
               observed: MacSightCaptureBinding? = nil, requiresWindow: Bool = true, structured: Bool = false, turn: Turn, context: MacOperationContext) async -> Sighted {
        let captureBinding = observed ?? MacSightCaptureBinding(frameID: UUID().uuidString)
        var left: [MacAXNativeElementIdentity] = []
        while true {
            captureBinding.root = nil
            captureBinding.window = nil
            let read = await readSight(part: part, app: app, pid: pid, window: window, seek: seek, captureBinding: captureBinding,
                requiresWindow: requiresWindow, turn: turn, context: context)
            let root = captureBinding.root, sighted = captureBinding.window?.nativeWindow
            if let file = captureBinding.file {
                guard case .next(let (state, _)) = read, state.percept.app?.processIdentifier == file.pid,
                      !Task.isCancelled, context.liveWindows.stands(file.window, until: context.readsUntil),
                      file.stands(captureBinding, context: context) else {
                    await setAside(captureBinding)
                    return .blind(Self.unconfirmedFile)
                }
            } else if let gone = [root, sighted == root ? nil : sighted].compactMap({ $0 })
                .first(where: { !context.liveWindows.stands($0, until: context.readsUntil) }) {
                await setAside(captureBinding)
                guard !left.contains(gone) else {
                    return .blind(MacFourVerbsReply(ok: false,
                        text: "The window I was reading has closed and no other stands in its place, so there is no window to see.",
                        detail: ["error": .string("no_window_in_app")]))
                }
                left.append(gone)
                continue
            }
            if let bound = context.actWindow, context.seat != nil, case .next = read,
               !bound.holdsWindow(captureBinding.window, savedAs: context.seat?.savedAs) {
                await setAside(captureBinding)
                return .blind(.init(ok: false, text: "I can no longer confirm the same window and document.",
                    detail: ["error": .string("sighted_window_changed")]))
            }
            captureBinding.publish()
            switch read {
            case .done(let sighted): return sighted
            case .next(let (sighting, scoped)):
                let result = renderSighting(sighting, scoped: scoped, structured: structured, context: context)
                if context.observingActResult, case .seen(let seen) = result {
                    context.actAfter?.last = captureBinding
                    context.actAfter?.lastRender = seen.render
                }
                return result
            }
        }
    }

    private func setAside(_ captureBinding: MacSightCaptureBinding) async {
        supplementalSource?.rejected()
        await MacLookFrameStore.shared.discard(frameId: captureBinding.frameID)
        if let view = captureBinding.viewID { await MacScreenViewStore.shared.invalidate(viewId: view) }
        captureBinding.startOver()
    }

    private func readSight(part: String?, app: String?, pid: Int32?, window: String?, seek: String?, captureBinding: MacSightCaptureBinding,
                           requiresWindow: Bool, turn: Turn, context: MacOperationContext) async -> SightStep<(SightState, SightPage)> {
        let continuation = turn.macContinuation.flatMap { $0.isPending ? $0 : nil }
        let app = continuation?.app?.bundleIdentifier ?? continuation?.app?.name ?? app
        let pid = pid ?? (app == nil && context.seat?.named == true ? context.seat?.pid : nil)
        let sighting: SightState
        switch await lookForSight(captureBinding: captureBinding, app: app, pid: continuation == nil ? pid : nil, window: window, part: part, seek: seek,
            requiresWindow: requiresWindow, turn: turn, context: context) {
        case .next(let looked): sighting = looked
        case .done(let sighted): return .done(sighted)
        }
        collectSightTargets(sighting)
        if !context.structuralOnlyActRead, let sighted = await mergeSupplement(sighting, app: app, turn: turn, context: context) { return .done(sighted) }
        focusSightTarget(sighting)
        let scoped: SightPage
        switch nativeSightPage(sighting, part: part) {
        case .next(let read): scoped = read
        case .done(let sighted):
            let diagnostics = sighting.supplementalDiagnostics
            if diagnostics["remedy"] != nil {
                return .done(.blind(.init(ok: false, text: Self.string(diagnostics["message"]) ?? "The screen capture failed.",
                    detail: diagnostics)))
            }
            return .done(sighted)
        }
        return .next((sighting, scoped))
    }

    private func lookForSight(captureBinding: MacSightCaptureBinding, app: String?, pid: Int32?, window: String?, part: String?, seek: String?,
                              requiresWindow: Bool, turn: Turn, context: MacOperationContext) async -> SightStep<SightState> {
        let result: MacControlResult
        do {
            var body: [String: JSONValue] = ["grade": .string("look"), "app_map": .bool(true)]
            if let app { body["app"] = .string(app) }
            if let pid { body["pid"] = .int(Int64(pid)) }
            if let window { body["window"] = .string(window) }
            if let part { body["section"] = .string(part) }
            if let seek = seek ?? part, !seek.isEmpty { body["seek"] = .string(seek) }
            result = try await context.holding(\.capture, captureBinding) { context in
                try await host.dispatch(action: "look", body: body, turn: turn, context: context)
            }
        } catch {
            return .done(.blind(Self.unknownActionReply(error, operation: "the look", app: app, readOnly: true)))
        }
        let output = Self.object(result.output)
        if result.ok, output["status"] == .string("ok"),
           output["running"] == .bool(false) || Self.windowlessApp(output) {
            var detail = Self.operationDetail(result).merging(output) { _, new in new }
            if requiresWindow {
                detail["status"] = .string("refused")
                detail["error"] = .string(output["running"] == .bool(false) ? "app_not_running" : "no_window_in_app")
            }
            return .done(.blind(MacFourVerbsReply(
                ok: !requiresWindow,
                text: Self.string(output["message"]) ?? "There is no readable window.",
                detail: detail
            )))
        }
        if result.error == "self_inspection_unsupported" {
            let route = Self.ownAppRoute()
            return .done(.blind(MacFourVerbsReply(ok: route.ok, text: route.text,
                detail: route.detail.merging(["frontmost_app": output["frontmost_app"] ?? .null,
                    "running_apps": output["running_apps"] ?? .null,
                    "running_apps_omitted": output["running_apps_omitted"] ?? .int(0)]) { current, _ in current })))
        }
        guard result.ok, let frameId = Self.string(output["frame_id"]), let percept = captureBinding.percept else {
            let why = Self.string(output["message"])
                ?? Self.string(output["note"])
                ?? (result.ok ? "The look returned no typed percept for this call."
                    : Self.lookRefusalWords(result.error ?? Self.string(output["status"]) ?? "unknown"))
            return .done(.blind(MacFourVerbsReply(
                ok: false,
                text: (result.error == "self_inspection_refused" ? "" : "I can't see the screen right now. ") + why + "\n" + Self.runningAppsLine(output),
                detail: Self.operationDetail(result).merging([
                    "error": .string(result.error ?? "look_failed"),
                    "message": .string(why),
                ]) { _, new in new }.merging(output["frontmost_app"].map { ["frontmost_app": $0] } ?? [:]) { current, _ in current }
                    .merging(output["requested_app"].map { ["requested_app": $0] } ?? [:]) { current, _ in current }
            )))
        }

        if percept.app?.bundleIdentifier == MacWakeGuard.loginWindowBundleID {
            return .done(.blind(MacFourVerbsReply(
                ok: false,
                text: MacScreenLock.reply,
                detail: ["error": .string("display_obstructed")]
            )))
        }

        guard let isFront = Self.bool(output["front"]) else {
            return .done(.blind(MacFourVerbsReply(ok: false,
                text: "The screen read did not establish whether this window is in front. Read the app again before acting.",
                detail: ["error": .string("foreground_evidence_unavailable")])))
        }
        return .next(SightState(captureBinding: captureBinding, result: result, output: output, frameId: frameId, percept: percept,
            isFront: isFront))
    }

    private func collectSightTargets(_ sighting: SightState) {
        let percept = sighting.percept
        let rows = sighting.rows, controls = sighting.controls
        var targets: [ActTarget] = []
        var rowRoleOrdinals: [String: Int] = [:]
        for (index, row) in rows.enumerated() {
            let kind = MacScreenRender.kindName(role: row.role)
            let roleOrdinal = (rowRoleOrdinals[kind] ?? 0) + 1
            rowRoleOrdinals[kind] = roleOrdinal
            targets.append(ActTarget(
                handle: row.handle,
                label: MacScreenText(row.label, redacted: row.labelJSON).display,
                kind: kind,
                secret: row.secret,
                ordinal: index + 1,
                roleOrdinal: roleOrdinal,
                enabled: row.enabled,
                frame: row.frame,
                viewId: nil,
                mark: nil,
                sourceAXPath: row.path
            ))
            targets[targets.count - 1].placeholder = MacPerceptionCompiler.displayText(row.placeholder, json: row.placeholderJSON)
            targets[targets.count - 1].isPositional = row.handleAmbiguous
        }
        let controlOrdinals = MacScreenRender.controlRoleOrdinals(for: controls)
        for control in controls {
            let kind = MacScreenRender.kindName(role: control.role)
            let display = MacScreenText(control.label, redacted: control.labelJSON).display
            let roleOrdinal = controlOrdinals[control.handle]
            targets.append(ActTarget(
                handle: control.handle,
                label: display,
                kind: kind,
                secret: control.secret,
                ordinal: nil,
                roleOrdinal: roleOrdinal,
                enabled: control.enabled,
                frame: control.frame,
                viewId: nil,
                mark: nil,
                sourceAXPath: control.path
            ))
            targets[targets.count - 1].placeholder = MacPerceptionCompiler.displayText(control.placeholder, json: control.placeholderJSON)
            targets[targets.count - 1].isPositional = control.handleAmbiguous
        }

        var landmarkRoleOrdinals: [String: Int] = [:]
        for landmark in percept.landmarks {
            guard let frame = landmark.frame, frame.w > 0, frame.h > 0 else { continue }
            let label = MacScreenText(
                landmark.label ?? landmark.kind,
                redacted: landmark.labelJSON ?? .string(landmark.kind)
            ).display
            let roleOrdinal = (landmarkRoleOrdinals[landmark.kind] ?? 0) + 1
            landmarkRoleOrdinals[landmark.kind] = roleOrdinal
            targets.append(ActTarget(
                handle: "",
                label: label,
                kind: landmark.kind,
                ordinal: nil,
                roleOrdinal: roleOrdinal,
                enabled: landmark.enabled,
                frame: frame,
                regionOnly: true,
                sourceAXPath: landmark.path
            ))
        }
        sighting.targets = targets
    }

    private func mergeSupplement(_ sighting: SightState, app: String?, turn: Turn, context: MacOperationContext) async -> Sighted? {
        let captureBinding = sighting.captureBinding
        let percept = sighting.percept
        let rows = sighting.rows
        var targets = sighting.targets
        var visibleFrame: MacAXFrame?
        var pointer: MacPointerPosition?
        var pointerFrame: MacAXFrame?
        var supplementalDiagnostics: [String: JSONValue] = [:]
        var nativeAXSupplement: MacFourVerbsSupplement?
        var mergedAXPaths: Set<[Int]> = []
        let supplement = await context.holding(\.capture, captureBinding) {
            context in await supplementalSource?.observe(app: app, turn: turn, context: context)
        }
        if let detail = supplement?.diagnostics, detail["remedy"] != nil {
            if context.observingActResult {
                sighting.supplementalDiagnostics = detail
                return nil
            }
            return .blind(MacFourVerbsReply(ok: false, text: Self.string(detail["message"]) ?? "The requested screen capture failed.", detail: detail))
        }
        if let supplement, await captureBinding.isCurrent(),
           Self.sameApp(percept: percept, supplement: supplement) {
            visibleFrame = supplement.visibleFrame
            pointer = supplement.pointer
            pointerFrame = supplement.pointerFrame ?? supplement.visibleFrame
            supplementalDiagnostics = supplement.diagnostics
            nativeAXSupplement = supplement
            for candidate in supplement.targets {
                let display = candidate.label?.display
                let duplicateIndex = Self.supplementalDuplicateIndex(candidate, among: targets)
                if let duplicateIndex {
                    if let path = candidate.sourceAXPath { mergedAXPaths.insert(path) }
                    let existing = targets[duplicateIndex]
                    let mergedLabel = existing.label ?? display
                    let mergedFrame = existing.frame ?? candidate.frame
                    let sameAXElement = existing.sourceAXPath == nil || candidate.sourceAXPath == nil
                        || existing.sourceAXPath == candidate.sourceAXPath
                    let mergedViewId = existing.viewId ?? (sameAXElement ? candidate.viewId : nil)
                    let mergedMark = existing.mark ?? (sameAXElement ? candidate.mark : nil)
                    var enriched = ActTarget(
                        handle: existing.handle,
                        label: mergedLabel,
                        aliases: (existing.aliases + candidate.aliases).reduce(into: []) {
                            if !$0.contains($1) { $0.append($1) }
                        },
                        kind: existing.kind,
                        secret: existing.secret || candidate.secret,
                        ordinal: existing.ordinal,
                        roleOrdinal: existing.roleOrdinal,
                        enabled: existing.enabled,
                        frame: mergedFrame,
                        observedFrame: existing.observedFrame ?? candidate.observedFrame,
                        excludedFrames: existing.excludedFrames + candidate.excludedFrames,
                        viewId: mergedViewId,
                        mark: mergedMark,
                        regionOnly: existing.regionOnly,
                        physicalOnly: existing.physicalOnly || candidate.physicalOnly,
                        motionUncertain: candidate.motionUncertain,
                        sourceAXPath: existing.sourceAXPath ?? candidate.sourceAXPath,
                        actions: sameAXElement ? candidate.actions : existing.actions,
                        settableAttributes: sameAXElement ? candidate.settableAttributes : existing.settableAttributes
                    )
                    enriched.placeholder = existing.placeholder
                    enriched.isPositional = existing.isPositional
                    targets[duplicateIndex] = enriched
                    continue
                }
                let roleOrdinal = candidate.ordinal ?? Self.nextRoleOrdinal(
                    for: candidate.kind, among: targets
                )
                targets.append(ActTarget(
                    handle: "",
                    label: display,
                    aliases: candidate.aliases,
                    kind: candidate.kind,
                    secret: candidate.secret,
                    ordinal: rows.isEmpty ? candidate.ordinal : nil,
                    roleOrdinal: roleOrdinal,
                    enabled: candidate.enabled,
                    frame: candidate.frame,
                    observedFrame: candidate.observedFrame,
                    excludedFrames: candidate.excludedFrames,
                    viewId: candidate.viewId,
                    mark: candidate.mark,
                    regionOnly: candidate.regionOnly,
                    physicalOnly: candidate.physicalOnly,
                    motionUncertain: candidate.motionUncertain,
                    sourceAXPath: candidate.sourceAXPath,
                    actions: candidate.actions,
                    settableAttributes: candidate.settableAttributes
                ))
            }
        } else if let supplement {
            if let supplementalSource { captureBinding.hold { supplementalSource.rejected() } }
            if Self.sameApp(percept: percept, supplement: supplement), let why = supplement.diagnostics["image_withheld_reason"] {
                supplementalDiagnostics["image_withheld_reason"] = why
            }
            supplementalDiagnostics["image_unavailable_reason"] = .string("capture_window_changed")
        }
        sighting.targets = targets
        sighting.visibleFrame = visibleFrame
        sighting.pointer = pointer
        sighting.pointerFrame = pointerFrame
        sighting.supplementalDiagnostics = supplementalDiagnostics
        sighting.nativeAXSupplement = nativeAXSupplement
        sighting.mergedAXPaths = mergedAXPaths
        return nil
    }

    private func focusSightTarget(_ sighting: SightState) {
        let percept = sighting.percept
        var targets = sighting.targets
        var focusedControl: (label: String, kind: String)?
        if let focus = percept.focus, let handle = focus.handle {
            let kind = MacScreenRender.kindName(role: focus.role)
            let label = focus.displayLabel ?? "focused \(kind)"
            if let index = targets.firstIndex(where: { $0.handle == handle }) {
                if targets[index].label == nil {
                    focusedControl = (label, kind)
                    targets[index].label = label
                    targets[index].aliases = Self.editableKinds.contains(kind)
                        ? Self.focusedEditableAliases(kind: kind)
                        : []
                } else if Self.editableKinds.contains(kind) {
                    targets[index].aliases = Self.focusedEditableAliases(kind: kind)
                }
            } else {
                focusedControl = (label, kind)
                targets.append(ActTarget(
                    handle: handle,
                    label: label,
                    aliases: Self.editableKinds.contains(kind)
                        ? Self.focusedEditableAliases(kind: kind)
                        : [],
                    kind: kind,
                    secret: MacScreenViewBuilder.isSecretField(role: focus.role, subrole: nil, label: focus.label),
                    ordinal: nil,
                    roleOrdinal: Self.nextRoleOrdinal(for: kind, among: targets),
                    enabled: focus.enabled,
                    frame: nil,
                    viewId: nil,
                    mark: nil,
                    sourceAXPath: focus.path
                ))
            }
        }
        sighting.targets = targets
        sighting.focusedControl = focusedControl
    }

    private func nativeSightPage(_ sighting: SightState, part: String?) -> SightStep<SightPage> {
        let output = sighting.output
        let frameId = sighting.frameId
        let percept = sighting.percept
        let nativeAXSupplement = sighting.nativeAXSupplement
        var targets = sighting.targets
        let zoom = Self.zoom(percept, rows: sighting.rows, controls: sighting.controls, supplement: nativeAXSupplement,
                             mergedAXPaths: sighting.mergedAXPaths, focusedControl: sighting.focusedControl, part: part)
        let pointerLine: String? = {
            guard let pointer = sighting.pointer else { return nil }
            guard let frame = sighting.pointerFrame else { return "POINTER: observed; surface position unavailable." }
            guard pointer.isInside(frame) else { return "POINTER: outside the observed surface." }
            let x = Int(((pointer.x - frame.x) / frame.w * 100).rounded())
            let y = Int(((pointer.y - frame.y) / frame.h * 100).rounded())
            return "POINTER: \(x)%,\(y)% of the observed surface (system position)."
        }()
        let windowKind = Self.string(output["window_kind"])
        let cutLine: String? = !percept.truncated ? nil
            : percept.truncationReasons.contains("ax_error")
            ? "partial: the app didn't answer every accessibility read; this is only the content read so far."
            : percept.truncationReasons.contains(where: { ["depth_cap", "node_cap", "time_budget"].contains($0) })
            ? "partial: budget reached; this is only the accessibility content read so far."
            : "partial: some accessibility content was not read (\(percept.truncationReasons.joined(separator: ", ")))."
        let rendererNote = Self.string(Self.object(output["seam"])["renderer_wait_note"])
        guard var nativePage = sighting.result.nativePage else {
            return .done(.blind(MacFourVerbsReply(ok: false,
                text: "raw view · accessibility · The look reader did not return a native screen page.",
                detail: ["error": .string("screen_page_unavailable")])))
        }
        var indexByHandle: [String: Int] = [:]
        for index in targets.indices where indexByHandle[targets[index].handle] == nil {
            indexByHandle[targets[index].handle] = index
        }
        for thing in nativePage.things {
            guard let address = try? JSONValue.parse(Data(thing.address.utf8)),
                  let handle = Self.string(Self.object(address)["handle"]),
                  let index = indexByHandle[handle] else { continue }
            targets[index].label = thing.name
            if thing.verbs.contains("press") { targets[index].actions = ["AXPress"] }
        }
        var nativeBlocks = Self.array(output["native_page_blocks"]).map(Self.object)
        if let nativeAXSupplement {
            do { try Self.addingNativeAX(nativeAXSupplement, to: &nativePage, blocks: &nativeBlocks, targets: targets, frameID: frameId) }
            catch {
                return .done(.blind(MacFourVerbsReply(ok: false,
                    text: "raw view · accessibility · The supplemental native surfaces could not be compiled: \(error.localizedDescription)",
                    detail: ["error": .string("screen_page_unavailable")])))
            }
        }
        let fullNativeText = nativePage.text
        var nativeZoomNote: String?
        if let part, Self.string(Self.object(output["seam"])["scope_name"]) == part {
            nativeZoomNote = "Read the named native section; its action addresses are unchanged."
        } else if let part {
            var page = nativePage
            let blocks = nativeBlocks
            var scopePaths: [[Int]] = []
            var scopeAddresses: Set<String> = []
            if case .hit(let target) = Self.resolve(part, among: targets) {
                if let path = target.sourceAXPath { scopePaths = [path] }
                else if let ordinal = target.roleOrdinal {
                    let selector = "\(target.kind) \(ordinal)"
                    for block in blocks where Self.string(block["target"]) == selector {
                        if let address = Self.string(block["address"]) { scopeAddresses.insert(address) }
                    }
                }
            } else {
                scopePaths = zoom.paths
            }
            if scopePaths.isEmpty {
                let needle = Self.normalize(part)
                scopePaths = blocks.compactMap { block in
                    guard let text = Self.string(block["text"]),
                          Self.normalize(text.trimmingCharacters(in: CharacterSet(charactersIn: "# \n"))) == needle else { return nil }
                    return Self.path(block["path"])
                }
            }
            if !scopePaths.isEmpty || !scopeAddresses.isEmpty {
                let selected = blocks.enumerated().filter { index, block in
                    if index < 2 { return true }
                    if let address = Self.string(block["address"]), scopeAddresses.contains(address) { return true }
                    let path = Self.path(block["path"])
                    return !path.isEmpty && scopePaths.contains { path.starts(with: $0) || $0.starts(with: path) }
                }.compactMap { Self.string($0.element["text"]) }
                page.text = selected.joined(separator: "\n")
                page.things = page.things.filter { page.text.contains("[" + SenseScreenThings.printed($0.address) + "]") }
                nativePage = page
                nativeZoomNote = "Read the named native section; its action addresses are unchanged."
            } else {
                if zoom.visual {
                    page.text = blocks.prefix(2).compactMap { Self.string($0["text"]) }.joined(separator: "\n")
                    page.things = []
                    nativePage = page
                    nativeZoomNote = "Read the observed visual surface; its existing name and region targets are unchanged."
                } else {
                    var names = Set<String>()
                    let sections = blocks.compactMap { block -> String? in
                        guard let text = Self.string(block["text"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                              text.hasPrefix("## ") || text.hasPrefix("### ") else { return nil }
                        let name = text.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
                        return !name.isEmpty && names.insert(name).inserted ? name : nil
                    }
                    let choices = sections.isEmpty ? page.things.map(\.name).filter { names.insert($0).inserted } : sections
                    let available = choices.isEmpty ? "Use mac.look without part for the window." : "Names I read: " + choices.joined(separator: " · ")
                    return .done(.blind(MacFourVerbsReply(ok: false,
                        text: "I couldn't find a section named \"\(part)\". " + available,
                        detail: ["error": .string("section_not_found"), "section": .string(part)])))
                }
            }
        }
        sighting.targets = targets
        return .next(SightPage(zoom: zoom, pointerLine: pointerLine, windowKind: windowKind, cutLine: cutLine, rendererNote: rendererNote,
            nativePage: nativePage, fullNativeText: fullNativeText, nativeZoomNote: nativeZoomNote))
    }

    private func renderSighting(_ sighting: SightState, scoped: SightPage, structured: Bool, context: MacOperationContext) -> Sighted {
        let captureBinding = sighting.captureBinding
        let output = sighting.output
        let frameId = sighting.frameId
        let percept = sighting.percept
        let supplementalDiagnostics = sighting.supplementalDiagnostics
        let nativeAXSupplement = sighting.nativeAXSupplement
        let windowKind = scoped.windowKind
        let pageText = (scoped.nativeZoomNote.map { $0 + "\n" } ?? "") + scoped.nativePage.text + scoped.zoom.pixelText
        let supplementConfirmed = nativeAXSupplement != nil && supplementalDiagnostics["image_unavailable_reason"] == nil
        let coverage = LookCoverage(seam: Self.object(output["seam"]), truncated: percept.truncated,
            unreadableEditors: Self.int(output["unreadable_editor_count"]) ?? 0,
            visualMissing: !context.structuralOnlyActRead && supplementalSource != nil && !supplementConfirmed,
            failedOCRTiles: Self.int(supplementalDiagnostics["vision_ocr_failed_tiles"]) ?? 0,
            menuIncomplete: output["menu_incomplete"] == .bool(true))
        let renderedText = (scoped.rendererNote.map { $0 + "\n" } ?? "")
            + coverage.notes
            + Self.runningAppsLine(output)
            + Self.otherWindowsLine(output)
            + Self.ownWindowsLine(pid: percept.app?.processIdentifier)
            + (percept.app.flatMap { $0.processIdentifier == 0 ? nil
                : MacAppActGate.actingLine(name: $0.name, bundleIdentifier: $0.bundleIdentifier, pid: $0.processIdentifier) + "\n" } ?? "")
            + pageText
            + (Self.string(supplementalDiagnostics["image_withheld_reason"]).map { "\nPixels withheld: \($0)\n" } ?? "")
            + (scoped.cutLine.map { "\n" + $0 + "\n" } ?? "") + (scoped.pointerLine.map { "\n" + $0 } ?? "")
        var pageDetail: [String: JSONValue] = [:]
        if structured || context.appCapture != nil {
            var page = scoped.nativePage
            page.text = renderedText
            do { pageDetail["native_page"] = try JSONValue.parse(JSONEncoder().encode(page)) }
            catch {
                return .blind(MacFourVerbsReply(ok: false,
                    text: "raw view · accessibility · The native screen page could not be encoded: \(error.localizedDescription)",
                    detail: ["error": .string("screen_page_unavailable")]))
            }
        }
        if structured {
            let eligibleReadouts: [JSONValue] = Self.array(output["readouts"]).compactMap { raw in
                let row = Self.object(raw)
                guard case .string? = row["handle"], row["handle_ambiguous"] == nil, case .string(let text)? = row["text"] else { return nil }
                let clipped = text.count > MacPerceptionCompiler.affordanceValueChars
                    ? String(text.prefix(MacPerceptionCompiler.affordanceValueChars)) + "…" : text
                return .object(["handle": row["handle"] ?? .null, "role": row["role"] ?? .null, "text": .string(clipped)])
            }
            let shown = Array(eligibleReadouts.prefix(MacPerceptionCompiler.maxReadouts))
            var controls: [String: JSONValue] = ["frame_id": .string(frameId), "readouts": .array(shown)]
            controls["app"] = output["app"] ?? .null
            controls["front"] = output["front"] ?? .bool(false)
            controls["affordances"] = output["affordances"] ?? .array([])
            controls["affordances_truncated"] = output["affordances_truncated"] ?? .bool(false)
            controls["affordances_omitted"] = output["affordances_omitted"] ?? .int(0)
            controls["readouts_omitted"] = .int(Int64(eligibleReadouts.count - shown.count))
            pageDetail["controls"] = .object(controls)
        }
        if let name = percept.app?.name {
            sawWindow?(name, windowKind, Self.array(output["readouts"]).compactMap { row in
                guard case .object(let fields) = row, let role = fields["role"]?.stringValue, role != "AXValueIndicator" else { return nil }
                return fields["text"]?.stringValue
            })
        }
        let windowNumber: JSONValue = captureBinding.window?.number.map { JSONValue.int(Int64($0)) } ?? .null
        return .seen(Sighting(
            render: renderedText, windowTextComplete: coverage.windowTextComplete,
            effectRender: ([MacScreenPageCompiler.actLine(frameID: frameId), SenseScreenThings.accessibilityReadLine]
                .reduce(MacScreenPageCompiler.withoutMenuHint(scoped.fullNativeText)) { $0.replacingOccurrences(of: "\n" + $1, with: "") }
                + scoped.zoom.fullPixelText)
                .replacingOccurrences(of: frameId, with: "<frame>"),
            pointer: sighting.pointer,
            place: Self.place(percept),
            appName: percept.app?.name,
            bundleIdentifier: percept.app?.bundleIdentifier,
            pid: percept.app.map(\.processIdentifier).flatMap { $0 == 0 ? nil : $0 },
            isFront: sighting.isFront,
            visibleFrame: sighting.visibleFrame,
            windowFrame: Self.frame(output["window_frame"]),
            targets: sighting.targets,
            frameId: frameId,
            detail: [
                "frame_id": .string(frameId),
                "window_id": windowNumber,
                "partial": .bool(coverage.partial),
                "coverage": coverage.detail,
                "truncation_reasons": .array(percept.truncationReasons.map(JSONValue.string)),
                "read_failures": .array(percept.readFailures.map(JSONValue.string)),
                "semantic_targets_omitted": .int(Int64(percept.affordancesOmitted)),
                "seam": output["seam"] ?? .null,
            ].merging(pageDetail) { _, new in new }
                .merging(scoped.rendererNote.map { ["renderer_wait_note": JSONValue.string($0)] } ?? [:]) { current, _ in current }
                .merging(supplementalDiagnostics) { current, _ in current },
            windowKind: windowKind.map { $0 + Self.windowMark(captureBinding.window, context: context) },
            focusPath: percept.focus?.path,
            editableHandles: {
                let fieldRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
                let secure = Set(percept.affordances.filter {
                    $0.role == "AXSecureTextField" || $0.subrole == "AXSecureTextField"
                }.map(\.handle))
                var editable = Set(percept.affordances.filter {
                    fieldRoles.contains($0.role) || $0.subrole == "AXSearchField"
                }.map(\.handle)).subtracting(secure)
                if let focus = percept.focus, let handle = focus.handle,
                   fieldRoles.contains(focus.role), !secure.contains(handle) { editable.insert(handle) }
                return editable
            }(),
            focusSecure: {
                guard let focus = percept.focus else { return true }
                let read = percept.affordances.first { $0.path == focus.path }
                if read == nil, ["AXTextField", "AXComboBox"].contains(focus.role) { return true }
                return MacScreenViewBuilder.isSecretField(role: focus.role, subrole: nil, label: focus.label)
                    || read.map {
                        $0.secret || MacScreenViewBuilder.isSecretField(role: $0.role, subrole: $0.subrole, label: $0.label)
                    } == true
            }(),
            percept: percept,
            window: captureBinding.window,
            maskedImage: sighting.nativeAXSupplement == nil ? nil : captureBinding.maskedImage,
            observation: captureBinding.observation,
            supplementConfirmed: supplementConfirmed,
            viewID: nativeAXSupplement == nil ? nil : captureBinding.viewID,
            visualFailure: supplementalDiagnostics["remedy"] == nil ? nil : supplementalDiagnostics,
            nativeTargets: captureBinding.nativeTargets,
            observedText: Self.observedText(percept, supplement: nativeAXSupplement)
        ))
    }

    private static func windowMark(_ window: MacAXWindowIdentity?, context: MacOperationContext) -> String {
        guard let window, let native = window.nativeWindow, !PersonOnlyWindows.isOwnProcess(window.pid) else { return "" }
        let context = context.with(\.evidence, nil).with(\.attributeGaps, nil)
        let identifier = MacAXExecutionLane.sync { MacAXAttributeRead.copyString(native.element, kAXIdentifierAttribute, context: context) }
        return identifier.map { "#" + MacLookHandle.token(fingerprint: $0) } ?? ""
    }

    static func sameApp(percept: MacLookPercept, supplement: MacFourVerbsSupplement) -> Bool {
        if let lookID = percept.app?.bundleIdentifier, let viewID = supplement.bundleIdentifier {
            return lookID == viewID
        }
        guard let lookName = percept.app?.name, let viewName = supplement.appName else { return false }
        return normalize(lookName) == normalize(viewName)
    }


    private enum SightStep<Value> {
        case next(Value)
        case done(Sighted)
    }

    private final class SightState {
        let captureBinding: MacSightCaptureBinding
        let result: MacControlResult
        let output: [String: JSONValue]
        let frameId: String
        let percept: MacLookPercept
        let isFront: Bool
        let rows: [MacLookAffordance]
        let controls: [MacLookAffordance]
        var targets: [ActTarget] = []
        var visibleFrame: MacAXFrame?
        var pointer: MacPointerPosition?
        var pointerFrame: MacAXFrame?
        var supplementalDiagnostics: [String: JSONValue] = [:]
        var nativeAXSupplement: MacFourVerbsSupplement?
        var mergedAXPaths: Set<[Int]> = []
        var focusedControl: (label: String, kind: String)?

        init(captureBinding: MacSightCaptureBinding, result: MacControlResult, output: [String: JSONValue], frameId: String,
             percept: MacLookPercept, isFront: Bool) {
            self.captureBinding = captureBinding
            self.result = result
            self.output = output
            self.frameId = frameId
            self.percept = percept
            let parts = MacFourVerbs.partition(percept)
            self.rows = parts.rows
            self.controls = parts.controls
            self.isFront = isFront
        }
    }

    private struct SightPage {
        let zoom: (paths: [[Int]], visual: Bool, pixelText: String, fullPixelText: String)
        let pointerLine: String?
        let windowKind: String?
        let cutLine: String?
        let rendererNote: String?
        let nativePage: NativePage
        let fullNativeText: String
        let nativeZoomNote: String?
    }
}
