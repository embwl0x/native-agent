import Foundation
import ApplicationServices
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `MacControl+MenusAndClipboard.swift` | `MacControl`, `handleMenu`, `handleMenuPress` (stages `menuPressCommand`, `menuPressValidated` over one `MenuPressState`), `handleClipboardRead` |

extension MacControl {

    private enum MenuTarget {
        case app(MacAXAppInfo)
        case refused(MacControlResult)
    }

    private func menuTarget(_ body: [String: JSONValue], continuation: MacWorkContinuation? = nil, context: MacOperationContext) -> MenuTarget {
        let started = now()
        func refuse(_ code: String, _ words: String, _ extra: [String: JSONValue] = [:]) -> MacControlResult {
            var output: [String: JSONValue] = [
                "status": .string(code),
                "error": .string(code),
                "message": .string(words),
            ]
            for (key, value) in extra { output[key] = value }
            return MacControlResult(
                ok: false,
                action: "menu",
                output: .object(output),
                error: code,
                durationMs: Int(now().timeIntervalSince(started) * 1000)
            )
        }
        guard let requested = body["app"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines), !requested.isEmpty else {
            guard let front = continuation == nil ? accessibilitySource(context: context).actingApp(context: context) : continuation?.app else {
                return .refused(refuse(
                    "no_frontmost_app",
                    "Nothing is frontmost right now, so there is no menu bar to read."
                ))
            }
            return .app(front)
        }
        let resolution = MacBackgroundSight.resolve(
            requested,
            among: accessibilitySource(context: context).runningApps()
        )
        guard case .matched(let app) = resolution else {
            let code = resolution.failureCode ?? "app_not_running"
            return .refused(refuse(
                code,
                MacBackgroundSight.words(for: resolution, requested: requested)
                    ?? "I couldn't find a running app called \"\(requested)\".",
                ["requested_app": .string(requested)]
            ))
        }
        return .app(app)
    }

    func handleMenu(_ body: [String: JSONValue], context: MacOperationContext) async -> MacControlResult {
        let started = now()
        guard accessibilitySource(context: context).isTrusted() else { return axUntrustedResult(action: "menu") }
        let app: MacAXAppInfo
        switch menuTarget(body, context: context) {
        case .refused(let refusal): return refusal
        case .app(let hit): app = hit
        }
        if let refusal = await macAdmissionRefusal(pid: app.processIdentifier, action: "menu", reading: true, context: context) { return refusal }
        let selected = body["find"]?.stringValue.map(MacMenuBar.selection)
        let wantedLevels = selected.map {
            (MacMenuBar.isPath($0.path) ? MacMenuBar.components($0.path) : [$0.path]).map(MacMenuBar.normalized)
        } ?? []
        let wanted = wantedLevels.last.flatMap { $0.isEmpty ? nil : $0 }
        let roleName = body["role_name"]?.stringValue.map(MacMenuBar.normalized)
        func isWanted(_ item: MacMenuBar.Item) -> Bool {
            let levels = item.titlePath.map(MacMenuBar.normalized)
            guard levels.last == wanted else { return false }
            return wantedLevels.count == 1
                || (levels.count == wantedLevels.count && zip(levels, wantedLevels).allSatisfy { $0.hasPrefix($1) })
        }
        let wantedChord = body["chord"]?.stringValue
            .flatMap { try? MacKeySyntax.parseChords($0) }.flatMap { $0.count == 1 ? $0.first : nil }
        func shortcut(_ item: MacMenuBar.Item) -> (glyphs: String, chord: String)? {
            guard case .resolved(let element) = accessibilityActSource(context: context).resolve(menuPath: item.path, inAppPid: app.processIdentifier,
                titlePath: nil, context: context) else { return nil }
            return accessibilityActSource(context: context).menuShortcut(element, context: context)
        }
        func hasChord(_ item: MacMenuBar.Item) -> Bool {
            guard let wantedChord, item.hasSubmenu == false,
                  let shortcut = shortcut(item),
                  let chord = try? MacKeySyntax.parseChords(shortcut.chord).first else { return false }
            return chord.keyCode == wantedChord.keyCode && chord.modifiers == wantedChord.modifiers
        }
        let reading = MacMenuBar.read(
            source: accessibilitySource(context: context), pid: app.processIdentifier,
            top: wantedLevels.count > 1 ? wantedLevels.first : nil,
            depth: wanted == nil && wantedChord == nil ? MacMenuBar.maxPathDepth : MacMenuBar.findPathDepth
        , context: context)
        let statesKnown = actingPID(context: context) == app.processIdentifier
        let words = body["words"]?.stringValue.map { $0.lowercased().split { !$0.isLetter && !$0.isNumber } }
        let listed = words.map { words in
            MacMenuBar.Reading(items: reading.items.filter { item in
                let path = item.titlePath.joined(separator: " ").lowercased()
                return words.allSatisfy(path.contains)
            }, truncated: reading.truncated, incomplete: reading.incomplete, unavailable: reading.unavailable, attributeGaps: reading.attributeGaps)
        } ?? reading
        let depth = words == nil ? MacMenuBar.maxPathDepth : MacMenuBar.findPathDepth
        if let unavailable = reading.unavailable {
            var output = MacMenuBar.json(listed, statesKnown: statesKnown, depth: depth).objectValue ?? [:]
            output["app"] = app.toJSON()
            output["message"] = .string(
                unavailable == "no_menu_bar"
                    ? "\(app.name) publishes no menu bar, so there is nothing to list."
                    : "I couldn't read all of \(app.name)'s menus. \(unavailable)"
            )
            return MacControlResult(
                ok: false,
                action: "menu",
                output: .object(output),
                error: unavailable,
                durationMs: Int(now().timeIntervalSince(started) * 1000)
            )
        }
        var listing = MacMenuBar.listing(listed, statesKnown: statesKnown, depth: depth)
        listing.app = MacAppSeen(app)
        if wanted != nil || wantedChord != nil {
            func exact(_ item: MacMenuBar.Item) -> [Bool] {
                zip(item.titlePath.map(MacMenuBar.normalized), wantedLevels).map { $0 == $1 }
            }
            let literalHits = reading.items.filter(isWanted)
            let nameHits = literalHits.isEmpty && wantedLevels.count == 1 && roleName != nil
                ? reading.items.filter { $0.titlePath.last.map(MacMenuBar.normalized) == roleName }
                : literalHits
            var hits = wanted == nil
                ? reading.items.filter(hasChord)
                : nameHits.enumerated().sorted {
                    exact($0.element) != exact($1.element)
                        ? exact($0.element).lexicographicallyPrecedes(exact($1.element)) { $0 && !$1 }
                        : $0.offset < $1.offset
                }.map(\.element)
            if wantedLevels.count > 1, let first = hits.first {
                let best = exact(first)
                hits = hits.filter { exact($0) == best }
            }
            hits = MacMenuBar.uniqueCommands(hits, prefer: hasChord)
            let choices = hits
            if let occurrence = selected?.occurrence {
                let paths = Set(hits.map { $0.titlePath.map(MacMenuBar.normalized) })
                if paths.count == 1 {
                    hits = hits.indices.contains(occurrence - 1) ? [hits[occurrence - 1]] : []
                }
            }
            listing.foundCount = hits.count
            listing.found = hits.prefix(3).map { item in
                var row = MacMenuBar.command(item, among: choices, depth: MacMenuBar.findPathDepth, statesKnown: statesKnown)
                if let shortcut = shortcut(item) {
                    row.shortcut = shortcut.glyphs
                    row.chord = shortcut.chord
                }
                return row
            }
        }
        return MacControlResult(listing, action: "menu", durationMs: Int(now().timeIntervalSince(started) * 1000))
    }

    func handleMenuPress(_ body: [String: JSONValue], turn: Turn, context: MacOperationContext) async -> MacControlResult {
        let started = now()
        guard accessibilitySource(context: context).isTrusted() else { return axUntrustedResult(action: "menu_press") }
        let press = MenuPressState(started: started, now: now)
        let requested: String
        if case .array(let parts)? = body["path"] {
            var levels: [String] = []
            for part in parts {
                guard case .string(let text) = part else {
                    return press.refuse("bad_path", "menu_press path as a list takes one menu title per entry, as text.")
                }
                let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, title.rangeOfCharacter(from: CharacterSet(charactersIn: "›»→>/|")) == nil else {
                    return press.refuse(
                        "bad_path", "A listed menu title is empty or contains a level separator (› » → > / |); give each level as its own entry."
                    )
                }
                levels.append(title)
            }
            requested = levels.joined(separator: " › ")
        } else {
            requested = body["path"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        guard !requested.isEmpty else {
            return press.refuse(
                "missing_path",
                "menu_press needs `path` — the menu path to press, like \"File › Export › PDF\" (a string, or its components as a list)."
            )
        }
        let continuation = turn.macContinuation.flatMap { $0.isPending ? $0 : nil }
        let app: MacAXAppInfo
        switch menuTarget(body, continuation: continuation, context: context) {
        case .refused(let refusal): return refusal
        case .app(let hit): app = hit
        }
        if let continuation, continuation.app?.processIdentifier != app.processIdentifier {
            return press.refuse("continuation_target_mismatch", continuation.modelContext(context: context))
        }
        if let refusal = await macAdmissionRefusal(pid: app.processIdentifier, action: "menu_press", reading: false, context: context) { return refusal }
        let sighted = context.sightedHandWindow.flatMap { $0.pid == app.processIdentifier ? $0 : nil }
        if context.seat == nil {
            return await seated(on: app.processIdentifier, window: continuation?.window ?? sighted, named: true, action: "menu_press", turn: turn, context: context) {
                await handleMenuPress(body, turn: turn, context: $0)
            }
        }
        let item: MacMenuBar.Item
        let reading: MacMenuBar.Reading
        switch menuPressCommand(body, requested: requested, app: app, continuation: continuation, press: press, context: context) {
        case .refused(let refusal): return refusal
        case .found(let hit, let read):
            item = hit
            reading = read
        }
        let held = await MacBodyNerve.holding(continuation?.window, pid: app.processIdentifier, turn: turn, context: context, expect: .elementOrSurface) {
            await context.keyed {
                await menuPressValidated(press, item: item, app: app, requested: requested,
                    reading: reading, continuation: continuation, turn: turn, context: context)
            }
        }
        let receipt = held.receipt
        if held.value.ok, held.value.verification == .unverified, receipt["sheet_appeared"] == .bool(true),
           case .object(let fields) = held.value.output {
            let seen = MacActClosedLoop.ActClassification(status: "acted", note: MacWindowSurface.Change.attached.rawValue).receipt
            return MacControlResult(ok: true, action: held.value.action,
                output: .object(fields.merging(receipt) { _, new in new }.merging(seen) { _, new in new }),
                error: nil, durationMs: held.value.durationMs)
        }
        return held.value.recording(receipt)
    }

    private enum MenuPressCommand {
        case refused(MacControlResult)
        case found(MacMenuBar.Item, MacMenuBar.Reading)
    }

    private func menuPressCommand(
        _ body: [String: JSONValue], requested: String, app: MacAXAppInfo, continuation: MacWorkContinuation?,
        press: MenuPressState, context: MacOperationContext
    ) -> MenuPressCommand {
        let reading = MacMenuBar.read(
            source: accessibilitySource(context: context), pid: app.processIdentifier,
            matchingPath: MacMenuBar.components(MacMenuBar.selection(requested).path),
            depth: MacMenuBar.findPathDepth
        , context: context)
        if let unavailable = reading.unavailable {
            return .refused(press.refuse(
                unavailable,
                "\(app.name)'s menu items could not be read: \(unavailable). No command was pressed."
            ))
        }
        guard !reading.truncated else {
            return .refused(press.refuse("menu_coverage_incomplete", """
                The requested menu branch's items could not be read completely; command absence or uniqueness is unknown. No command was pressed. \
                Read that branch before continuing.
                """,
                          ["attribute_gaps": .array(reading.attributeGaps.map(JSONValue.string))]))
        }
        let wantedChord = body["chord"]?.stringValue
            .flatMap { try? MacKeySyntax.parseChords($0) }.flatMap { $0.count == 1 ? $0.first : nil }
        func hasChord(_ item: MacMenuBar.Item) -> Bool {
            guard let wantedChord,
                  case .resolved(let element) = accessibilityActSource(context: context).resolve(menuPath: item.path, inAppPid: app.processIdentifier,
                      titlePath: item.titlePath, context: context),
                  let shortcut = accessibilityActSource(context: context).menuShortcut(element, context: context),
                  let chord = try? MacKeySyntax.parseChords(shortcut.chord).first else { return false }
            return chord.keyCode == wantedChord.keyCode && chord.modifiers == wantedChord.modifiers
        }
        let resolution = MacMenuBar.resolve(requested, among: reading.items, prefer: hasChord)
        let item: MacMenuBar.Item
        switch resolution {
        case .matched(let hit), .disabled(let hit), .unavailable(let hit): item = hit
        case .ambiguous, .notFound:
            var code = "menu_path_not_found"
            var words = MacMenuBar.words(for: resolution, requested: requested, among: reading.items)
                ?? "I couldn't find \"\(requested)\" in \(app.name)'s menu bar."
            if case .ambiguous = resolution {
                code = "menu_path_ambiguous"
                let wanted = MacMenuBar.components(MacMenuBar.selection(requested).path).map(MacMenuBar.normalized)
                let matches = reading.items.filter { $0.titlePath.map(MacMenuBar.normalized) == wanted }
                let commands = MacMenuBar.uniqueCommands(matches, prefer: hasChord)
                let chords = commands.compactMap { item -> String? in
                    guard case .resolved(let element) = accessibilityActSource(context: context).resolve(
                        menuPath: item.path, inAppPid: app.processIdentifier, titlePath: item.titlePath, context: context),
                          let shortcut = accessibilityActSource(context: context).menuShortcut(element, context: context) else { return nil }
                    let name = MacScreenViewTextRedaction.redactedLegendString(
                        MacMenuBar.choice(item, among: commands), valueChars: MacMenuBar.pathChars(MacMenuBar.findPathDepth) + 24)
                    return (name.stringValue ?? "[redacted]") + ": " + shortcut.chord
                }
                if !chords.isEmpty {
                    words += " Key chords: " + chords.joined(separator: "; ") + ". Use mac.act with verb:key and target:the chord."
                }
            }
            return .refused(press.refuse(
                code,
                words,
                ["requested_path": .string(requested)]
            ))
        }
        if let refusal = continuation?.refusal(context: context) {
            return .refused(press.refuse("continuation_unavailable", refusal))
        }
        return .found(item, reading)
    }

    private func menuPressValidated(
        _ press: MenuPressState, item: MacMenuBar.Item, app: MacAXAppInfo, requested: String,
        reading: MacMenuBar.Reading, continuation: MacWorkContinuation?, turn: Turn,
        context: MacOperationContext
    ) async -> MacControlResult {
        let pid = app.processIdentifier
        let source = accessibilityActSource(context: context)
        func capturedWindowRefusal() -> MacControlResult? {
            guard let continuation, continuation.window?.nativeWindow == nil ||
                source.focusedWindow(pid: pid, context: context)?.identity.nativeWindow != continuation.window?.nativeWindow else { return nil }
            return press.refuse("continuation_unavailable", "The captured window could not be confirmed before the menu press.")
        }
        let validation = MacWaitSignals(effects: effectObserverSource, activation: defaultMacAppActivationObserverSource(), pid: pid)
        var recheck: MacAXPidResolution = .pathNotFound
        _ = await macSettle("menu_validation", signals: validation, patience: Double(MacActClosedLoop.navigationWaitMs) / 1000) {
            recheck = source.resolve(menuPath: item.path, inAppPid: pid, titlePath: item.titlePath, context: context)
            guard case .resolved(let fresh) = recheck else { return true }
            return fresh.enabled == true
        }
        validation.stop()
        if Task.isCancelled || context.expired { return press.refuse("app_stopped", "Stopped while validating the menu; no command was pressed.") }
        let target: MacAXActTarget
        switch recheck {
        case .resolved(let fresh): target = fresh
        case .unavailable(let detail): return press.refuse("ax_evidence_unavailable", detail)
        case .menuPathDrifted: return press.refuse("menu_path_drifted", "The menu changed, so the selected command was not pressed. Read the menu again.")
        case .pathNotFound:
            return press.refuse("menu_path_unavailable",
                "The selected menu path could not be revalidated at its observed AX address; its current items are unknown. "
                    + "No command was pressed. Read the menu again.")
        case .appGone, .windowGone: return press.refuse("app_gone", "\(app.name)'s menu bar is not reachable any more.")
        }
        if target.enabled != true {
            let state: MacMenuBar.Resolution = target.enabled == nil ? .unavailable(item) : .disabled(item)
            return press.refuse(target.enabled == nil ? "menu_item_state_unavailable" : "menu_item_disabled",
                MacMenuBar.words(for: state, requested: requested, among: reading.items) ?? MacActClosedLoop.unreadableEffect,
                ["requested_path": .string(requested)])
        }
        if let refusal = continuation?.refusal(context: context) {
            return press.refuse("continuation_unavailable", refusal)
        }
        let save = item.titlePath.last.map(MacMenuBar.normalized) == "save" || source.menuShortcut(target, context: context)?.chord == "cmd+s"
        let parent = continuation?.window ?? source.focusedWindow(pid: pid, context: context)?.identity
        let saving = save ? await MacSavedFile.aim(window: parent?.nativeWindow, panel: nil, pid: pid, turn: turn, context: context) : nil
        let watch = saving == nil ? MacThingWatch(pid: pid, askedOfWindow: true, context: context) : nil
        if let refusal = capturedWindowRefusal() { return refusal }
        if let seat = context.seat, seat.pid == pid, !seat.holdsKeys, MacSeat.focusedWindow(of: pid, live: seat.live) != nil {
            return press.refuse("front_window_changed", "\(app.name)'s key window is not the window this command is for, so it was not pressed.")
        }
        if continuation == nil, let sighted = context.sightedHandWindow, sighted.pid == pid,
           let reason = MacCommandWindow.refusal(for: item.display, from: sighted, context: context) {
            return press.refuse("command_window_changed", reason + " It was not pressed. Name the window you mean and act again.",
                ["effects": .string("none")])
        }
        let signals = MacWaitSignals(effects: effectObserverSource, activation: defaultMacAppActivationObserverSource(), pid: pid)
        defer { signals.stop() }
        let performedAt = now()
        let outcome = source.perform(target, action: "AXPress", turn: turn, context: context)
        func unproven(_ code: String, _ words: String, _ verdict: MacActClosedLoop.ActClassification? = nil,
                      saved: MacSavedFile.Seen? = nil) -> MacControlResult {
            var evidence = (verdict?.receipt ?? [:]).merging(outcome.receipt) { _, new in new }
            evidence["requested_path"] = .string(item.display)
            evidence["saved_file"] = saved?.receipt
            evidence["pressed"] = outcome.emissionAttempted ? .null : .bool(false)
            evidence["effects"] = .string(outcome.emissionAttempted ? "unknown" : "none")
            evidence["effects_may_have_occurred"] = .bool(outcome.emissionAttempted)
            evidence["verification"] = .string(MotorVerificationState.unverified.rawValue)
            return press.refuse(code, words, evidence)
        }
        guard outcome.emissionAttempted else {
            return unproven("menu_press_refused", "The press on \"\(item.display)\" was refused before it was sent. " + (outcome.cause ?? outcome.rawValue))
        }
        var savedFile: MacSavedFile.Seen?
        let unseen = MacActClosedLoop.ActClassification(status: "acted_unobserved", reason: "effect_unreadable", note: MacActClosedLoop.unreadableEffect)
        var verdict = unseen
        _ = await macSettle("menu_press", signals: signals, patience: Double(save ? MacActClosedLoop.navigationWaitMs : MacActClosedLoop.defaultWaitMs) / 1000,
            quiet: saving == nil ? MacThingWatch.quiet : nil) {
            if let saving {
                let seen = await saving.seen(context: context)
                (savedFile, verdict) = (seen, seen.verdict)
                return seen.endsObservation
            }
            let answer = watch?.answer(context: context)
            verdict = answer?.verdict ?? unseen
            return answer?.ends == true
        }
        if !outcome.isSent {
            verdict = verdict.afterAnError
            guard verdict.status == "acted" else {
                return unproven("menu_press_outcome_unknown",
                    "The press on \"\(item.display)\" was sent. " + (verdict.note ?? MacActClosedLoop.unreadableEffect), verdict, saved: savedFile)
            }
        }
        let wait = signals.collector.effectWait(startedAt: performedAt)
        return MacControlResult(MenuPressed(
            path: MacScreenViewTextRedaction.redactedLegendString(item.display, valueChars: MacMenuBar.pathChars(MacMenuBar.findPathDepth)),
            app: MacAppSeen(app), pressed: outcome == .performed ? true : nil, opensSubmenu: item.hasSubmenu, savedFile: savedFile?.saved,
            notifications: wait.notifications.isEmpty ? nil : wait.notifications),
            action: "menu_press", durationMs: Int(now().timeIntervalSince(press.started) * 1000),
            (outcome == .performed ? [:] : outcome.receipt).merging(verdict.receipt) { _, new in new })
    }


    func handleClipboardRead(_ body: [String: JSONValue]) -> MacControlResult {
        let started = now()
        guard let contents = pasteboardSource.read() else {
            return MacControlResult(
                ok: false,
                action: "clipboard_read",
                output: .object([
                    "available": .bool(false),
                    "note": .string("The clipboard was unavailable or changed while it was being read."),
                ]),
                error: "clipboard_unavailable",
                durationMs: Int(now().timeIntervalSince(started) * 1000)
            )
        }
        let maxChars = MacClipboardRead.clampedMaxChars(body["max_chars"]?.integerValue.flatMap(Int.init(exactly:)))
        var clipboard = ClipboardContents(chars: 0, truncated: false, hasText: contents.text != nil,
            types: contents.types.map { ClipboardType(type: $0.identifier, bytes: $0.bytes) },
            hasNonText: MacClipboardRead.hasNonTextTypes(contents.types), changeCount: contents.changeCount)
        if contents.concealed { clipboard.note = "The clipboard holds concealed content; its text is not read." }
        if maxChars == 0 {
            clipboard.chars = contents.text?.count ?? 0
            clipboard.returnedChars = 0
            clipboard.truncated = !(contents.text?.isEmpty ?? true)
            clipboard.metadataOnly = true
        } else if let raw = contents.text {
            let redaction = MacClipboardRead.redacted(raw)
            let cut = MacClipboardRead.truncated(redaction.text, maxChars: maxChars)
            clipboard.text = cut.text
            clipboard.chars = redaction.text.count
            clipboard.truncated = cut.truncated
            if cut.truncated { clipboard.returnedChars = cut.text.count }
            if redaction.didRedact { clipboard.redactions = redaction.rows }
        }
        return MacControlResult(clipboard, action: "clipboard_read", durationMs: Int(now().timeIntervalSince(started) * 1000))
    }

    func handleClipboardWrite(_ body: [String: JSONValue], context: MacOperationContext, startedAtUptime: TimeInterval?) async -> MacControlResult {
        let started = now()
        func refuse(_ reason: String, _ words: String, effects: String = "none", remedy: JSONValue? = nil) -> MacControlResult {
            MacControlResult(
                ok: false,
                action: "clipboard_write",
                output: .object(["written": .bool(false), "note": .string(words),
                    "reason": .string(reason), "effects": .string(effects), "remedy": remedy ?? .null]),
                error: reason,
                durationMs: Int(now().timeIntervalSince(started) * 1000)
            )
        }
        guard let text = body["text"]?.stringValue else {
            return refuse("missing_text", "clipboard_write needs `text` — the characters to put on the clipboard.")
        }
        guard text.count <= MacClipboardRead.maxWriteChars else {
            return refuse(
                "text_too_long",
                "That is \(text.count) characters; the clipboard write is bounded at "
                    + "\(MacClipboardRead.maxWriteChars)."
            )
        }
        let source = pasteboardSource
        let written: Bool? = await MainActor.run {
            context.driver?.withForegroundEmission(context: context) {
                guard let startedAtUptime,
                      MacPersonInput.sinceAnyInput() > ProcessInfo.processInfo.systemUptime - startedAtUptime else { return nil }
                return source.write(text: text)
            }
        }
        guard let written else {
            return refuse("clipboard_write_interrupted", "The clipboard write stopped before changing the clipboard.")
        }
        guard written else {
            return refuse("clipboard_write_refused", """
                The clipboard write failed after it may have cleared the previous contents. Read the clipboard before deciding what to write.
                """,
                effects: "unknown", remedy: .object([
                    "instruction": .string("Inspect the clipboard's current contents before another write."),
                    "next_call": .object(["tool": .string("app"), "input": .object([
                        "action": .string("mac.clipboard_read"), "args": .object([:])])]),
                ]))
        }
        let readBack = pasteboardSource.read()
        MacClipboardRead.agentWrite.withLock { $0 = readBack?.text == text ? readBack?.changeCount : nil }
        return MacControlResult(ClipboardWritten(chars: text.count, verified: readBack?.text == text, changeCount: readBack?.changeCount),
            action: "clipboard_write", durationMs: Int(now().timeIntervalSince(started) * 1000))
    }
}

private struct MenuPressState {
    let started: Date
    let now: @Sendable () -> Date

    func refuse(_ code: String, _ words: String, _ extra: [String: JSONValue] = [:]) -> MacControlResult {
        var output: [String: JSONValue] = [
            "pressed": .bool(false),
            "status": .string(code),
            "error": .string(code),
            "message": .string(words),
        ]
        for (key, value) in extra { output[key] = value }
        return MacControlResult(
            ok: false,
            action: "menu_press",
            output: .object(output),
            error: code,
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        )
    }
}
