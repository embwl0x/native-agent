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
        if let pid = body["require_front_pid"]?.integerValue.flatMap(Int.init(exactly:)) {
            guard let front = accessibilitySource(context: context).frontmostApp(), Int(front.processIdentifier) == pid else {
                return .refused(refuse("front_changed", "That app is no longer in front, so nothing was pressed."))
            }
            return .app(front)
        }
        guard let requested = body["app"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines), !requested.isEmpty else {
            guard let front = continuation == nil ? accessibilitySource(context: context).frontmostApp() : continuation?.app else {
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
        let statesKnown = accessibilitySource(context: context).frontmostApp()?.processIdentifier == app.processIdentifier
        let words = body["words"]?.stringValue.map { $0.lowercased().split { !$0.isLetter && !$0.isNumber } }
        let listed = words.map { words in
            MacMenuBar.Reading(items: reading.items.filter { item in
                let path = item.titlePath.joined(separator: " ").lowercased()
                return words.allSatisfy(path.contains)
            }, truncated: reading.truncated, incomplete: reading.incomplete, unavailable: reading.unavailable, attributeGaps: reading.attributeGaps)
        } ?? reading
        var output: [String: JSONValue] = [:]
        if case .object(let menuJSON) = MacMenuBar.json(listed, statesKnown: statesKnown,
                                                         depth: words == nil ? MacMenuBar.maxPathDepth : MacMenuBar.findPathDepth) {
            output = menuJSON
        }
        output["trusted"] = .bool(true)
        output["app"] = app.toJSON()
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
            output["found"] = .array(hits.prefix(3).map { item in
                var row: [String: JSONValue] = [
                    "path": MacScreenViewTextRedaction.redactedLegendString(
                        MacMenuBar.choice(item, among: choices), valueChars: MacMenuBar.pathChars(MacMenuBar.findPathDepth) + 24
                    ),
                ]
                if statesKnown { row["enabled"] = item.enabled.map(JSONValue.bool) ?? .null }
                if !item.attributeGaps.isEmpty { row["attribute_gaps"] = .array(item.attributeGaps.map(JSONValue.string)) }
                if let shortcut = shortcut(item) {
                    row["shortcut"] = .string(shortcut.glyphs)
                    row["chord"] = .string(shortcut.chord)
                }
                return .object(row)
            })
        }
        if let unavailable = reading.unavailable {
            output["message"] = .string(
                unavailable == "no_menu_bar"
                    ? "\(app.name) publishes no menu bar, so there is nothing to list."
                    : "I can't read \(app.name)'s menu bar: \(unavailable)."
            )
            return MacControlResult(
                ok: false,
                action: "menu",
                output: .object(output),
                error: unavailable,
                durationMs: Int(now().timeIntervalSince(started) * 1000)
            )
        }
        return MacControlResult(
            ok: true,
            action: "menu",
            output: .object(output),
            error: nil,
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        )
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
        let item: MacMenuBar.Item
        let reading: MacMenuBar.Reading
        let requireFront: Bool
        let target: MacAXActTarget
        switch menuPressCommand(body, requested: requested, app: app, continuation: continuation, press: press, context: context) {
        case .refused(let refusal): return refusal
        case .found(let hit, let read, let front, let resolved):
            item = hit
            reading = read
            requireFront = front
            target = resolved
        }
        let background = !requireFront && accessibilitySource(context: context).frontmostApp()?.processIdentifier != app.processIdentifier
        let held = await MacBodyNerve.holding(continuation?.window, pid: app.processIdentifier, turn: turn, context: context,
                                              background: background, expect: .elementOrSurface) {
            let result = await menuPressValidated(press, target: target, item: item, app: app, requested: requested,
                reading: reading, requireFront: requireFront, continuation: continuation, turn: turn, context: context)
            guard press.validationOpened, !press.pressed else { return result }
            let cleanupContext = context.settling().with(\.driver, context.driver?.settlementBinding())
            let source = accessibilityActSource(context: cleanupContext)
            let cleanup: [String: JSONValue] = await settle {
                switch source.resolve(menuPath: Array(item.path.prefix(2)), inAppPid: app.processIdentifier,
                    titlePath: nil, context: cleanupContext) {
                case .resolved(let menu):
                    return source.perform(menu, action: "AXCancel", turn: turn, context: cleanupContext).receipt
                case .unavailable(let cause):
                    return ["ax_outcome": .string("unavailable"), "ax_emission_attempted": .bool(false), "ax_cause": .string(cause)]
                case .appGone, .pathNotFound, .menuPathDrifted, .windowGone:
                    return MacAXActOutcome.invalidTarget.receipt
                }
            }
            var output = result.output.objectValue!
            output["menu_cleanup"] = .object(cleanup)
            return MacControlResult(ok: result.ok, action: result.action,
                output: .object(output),
                error: result.error, durationMs: result.durationMs)
        }
        var receipt = held.receipt
        if held.value.ok, held.value.verification == .unverified, receipt["sheet_appeared"] == .bool(true),
           case .object(let fields) = held.value.output {
            let seen = MacActClosedLoop.ActClassification(status: "acted", note: MacWindowSurface.Change.attached.rawValue).receipt
            return MacControlResult(ok: true, action: held.value.action,
                output: .object(fields.merging(receipt) { _, new in new }.merging(seen) { _, new in new }),
                error: nil, durationMs: held.value.durationMs)
        }
        if held.value.ok, held.value.verification == .unverified {
            let path = held.value.output.objectValue?["path"]?.stringValue ?? "the selected menu command"
            receipt["message"] = .string(MacFourVerbs.unconfirmedMenuPress(path))
        }
        return held.value.recording(receipt)
    }

    private enum MenuPressCommand {
        case refused(MacControlResult)
        case found(MacMenuBar.Item, MacMenuBar.Reading, Bool, MacAXActTarget)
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
        let requireFront = body["require_front"] == .bool(true)
        let statesKnown = !requireFront && accessibilitySource(context: context).frontmostApp()?.processIdentifier == app.processIdentifier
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
        let commands = MacMenuBar.uniqueCommands(reading.items, prefer: hasChord)
        let resolution = MacMenuBar.resolve(requested, among: statesKnown ? commands : commands.map {
            MacMenuBar.Item(titlePath: $0.titlePath, path: $0.path, enabled: true, hasSubmenu: $0.hasSubmenu, commandKey: $0.commandKey,
                attributeGaps: $0.attributeGaps)
        }, prefer: hasChord)
        guard case .matched(let item) = resolution else {
            let code: String = {
                switch resolution {
                case .disabled: return "menu_item_disabled"
                case .unavailable: return "menu_item_state_unavailable"
                case .ambiguous: return "menu_path_ambiguous"
                default: return "menu_path_not_found"
                }
            }()
            var words = MacMenuBar.words(for: resolution, requested: requested, among: reading.items)
                ?? "I couldn't find \"\(requested)\" in \(app.name)'s menu bar."
            if case .ambiguous = resolution {
                let wanted = MacMenuBar.components(MacMenuBar.selection(requested).path).map(MacMenuBar.normalized)
                let chords = commands.filter { $0.titlePath.map(MacMenuBar.normalized) == wanted }.compactMap { item -> String? in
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
        let target: MacAXActTarget
        switch accessibilityActSource(context: context).resolve(
            menuPath: item.path,
            inAppPid: app.processIdentifier, titlePath: item.titlePath
        , context: context) {
        case .unavailable(let detail): return .refused(press.refuse("ax_evidence_unavailable", detail))
        case .resolved(let hit):
            target = hit
        case .menuPathDrifted: return .refused(press.driftRefusal())
        case .pathNotFound:
            return .refused(press.refuse(
                "menu_path_unavailable",
                "The selected menu path could not be revalidated at its observed AX address; its current items are unknown. "
                    + "No command was pressed. Read the menu again."
            ))
        default:
            return .refused(press.refuse(
                "app_gone",
                "\(app.name)'s menu bar is not reachable any more."
            ))
        }
        if requireFront, accessibilitySource(context: context).frontmostApp()?.processIdentifier != app.processIdentifier {
            return .refused(press.refuse("front_changed", "\(app.name) is no longer in front, so nothing was pressed."))
        }
        if let refusal = continuation?.refusal(context: context) {
            return .refused(press.refuse("continuation_unavailable", refusal))
        }
        return .found(item, reading, requireFront, target)
    }

    private func menuPressValidated(
        _ press: MenuPressState, target: MacAXActTarget, item: MacMenuBar.Item, app: MacAXAppInfo, requested: String,
        reading: MacMenuBar.Reading, requireFront: Bool, continuation: MacWorkContinuation?, turn: Turn,
        context: MacOperationContext
    ) async -> MacControlResult {
        var target = target
        let pid = app.processIdentifier
        let source = accessibilityActSource(context: context)
        let emissionContext = context.with(\.requiredFrontPid, requireFront ? pid : nil)
        func frontRefusal() -> MacControlResult? {
            guard requireFront, accessibilitySource(context: context).frontmostApp()?.processIdentifier != pid else { return nil }
            return press.refuse("front_changed", "\(app.name) is no longer in front, so nothing was pressed.")
        }
        func capturedWindowRefusal() -> MacControlResult? {
            guard let continuation, continuation.window?.nativeWindow == nil ||
                source.focusedWindow(pid: pid, context: context)?.identity.nativeWindow != continuation.window?.nativeWindow else { return nil }
            return press.refuse("continuation_unavailable", "The captured window could not be confirmed before the menu press.")
        }
        if requireFront, target.enabled == false, let top = item.path.first,
           case .resolved(let bar) = accessibilityActSource(context: context).resolve(menuPath: [top], inAppPid: app.processIdentifier, titlePath: nil,
               context: context) {
            guard MacMenuBar.cleanTitle(bar.title ?? bar.value) == item.titlePath.first else {
                return press.driftRefusal()
            }
            let validation = MacWaitSignals(effects: effectObserverSource,
                activation: defaultMacAppActivationObserverSource(), pid: app.processIdentifier)
            defer { validation.stop() }
            if let refusal = capturedWindowRefusal() { return refusal }
            if let refusal = frontRefusal() { return refusal }
            press.validationOpened = source.perform(bar, action: "AXPress", turn: turn, context: emissionContext).emissionAttempted
            _ = await macSettle("menu_validation", signals: validation, patience: 0.15) {
                guard case .resolved(let fresh) = self.accessibilityActSource(context: context).resolve(
                    menuPath: item.path, inAppPid: app.processIdentifier, titlePath: item.titlePath, context: context) else { return false }
                return fresh.enabled == true
            }
            if Task.isCancelled || context.expired { return press.refuse("app_stopped", "Stopped while validating the menu; no command was pressed.") }
            let recheck = source.resolve(menuPath: item.path, inAppPid: pid, titlePath: item.titlePath, context: context)
            guard case .resolved(let fresh) = recheck else { return press.revalidationRefusal(recheck) }
            target = fresh
            if target.enabled != true {
                return press.refuse(
                    "menu_item_disabled",
                    MacMenuBar.words(for: .disabled(item), requested: requested, among: reading.items) ?? "\"\(item.display)\" is greyed out.",
                    ["requested_path": .string(requested)]
                )
            }
        }
        let recheck = source.resolve(menuPath: item.path, inAppPid: pid, titlePath: item.titlePath, context: context)
        guard case .resolved(let fresh) = recheck else { return press.revalidationRefusal(recheck) }
        target = fresh
        if requireFront, target.enabled != true {
            return press.refuse(
                "menu_item_disabled",
                MacMenuBar.words(for: .disabled(item), requested: requested, among: reading.items) ?? "The menu item is greyed out.",
                ["requested_path": .string(requested)]
            )
        }
        if let refusal = frontRefusal() { return refusal }
        if let refusal = continuation?.refusal(context: context) {
            return press.refuse("continuation_unavailable", refusal)
        }
        let windowsBefore: [MacAXWindowRef]
        do { windowsBefore = try accessibilityActSource(context: context).windows(pid: pid, context: context) }
        catch { return press.refuse("window_evidence_unavailable", error.localizedDescription) }
        let command = item.titlePath.last.map(MacMenuBar.normalized)
        let selectAll = command == "select all" || source.menuShortcut(target, context: context)?.chord == "cmd+a"
        let bold = command == "bold"
        let save = command == "save"
        let editor = bold ? source.focusedElement(pid: pid, context: context) : nil
        let collector = MacAXEffectCollector()
        let observation = effectObserverSource.install(
            pid: pid, kinds: MacActClosedLoop.notificationKinds,
            onNotification: { collector.record($0) })
        defer { observation?.stop() }
        let surfaceCommand = !selectAll && !bold
        let listed = surfaceCommand ? MacWindowSurface.listed(pid, context) : nil
        let parent = continuation?.window ?? source.focusedWindow(pid: pid, context: context)?.identity
        let surface = surfaceCommand ? MacWindowSurface(parent, context: context) : nil
        func edited() -> Bool? {
            guard let window = parent?.nativeWindow else { return nil }
            return MacAXExecutionLane.sync { MacAXAttributeRead.copyBool(window.element, kAXEditedAttribute, context: context) }
        }
        func formatting() -> (range: NSRange, bold: Bool)? {
            guard let editor else { return nil }
            return (source as? SystemMacAXActSource)?.selectedBold(editor, context: context)
        }
        let editedBefore = save ? edited() : nil
        let formatBefore = bold ? formatting() : nil
        if let refusal = capturedWindowRefusal() { return refusal }
        if let refusal = frontRefusal() { return refusal }
        let performedAt = now()
        let outcome = source.perform(target, action: "AXPress", turn: turn, context: emissionContext)
        guard outcome == .performed else {
            var evidence = outcome.receipt
            evidence["requested_path"] = .string(item.display)
            evidence["pressed"] = outcome.emissionAttempted ? .null : .bool(false)
            evidence["effects"] = .string(outcome.emissionAttempted ? "unknown" : "none")
            evidence["effects_may_have_occurred"] = .bool(outcome.emissionAttempted)
            evidence["verification"] = .string(MotorVerificationState.unverified.rawValue)
            if outcome.emissionAttempted {
                evidence["ax_readback"] = accessibilityActSource(context: context).reread(target, context: context).map {
                    MacActReceiptRendering.actedElementJSON($0, redactingValue: true)
                } ?? .null
            }
            return press.refuse(
                outcome.emissionAttempted ? "menu_press_outcome_unknown" : "menu_press_refused",
                (outcome.emissionAttempted
                    ? """
                        The press on \"\(item.display)\" was attempted, but \(app.name)'s reply did not establish its result. Inspect the app before another \
                        action.\u{20}
                        """
                    : "The press on \"\(item.display)\" was refused before emission. ")
                    + (outcome.cause ?? outcome.rawValue), evidence
            )
        }
        press.pressed = true
        func pass() -> MacActClosedLoop.ActClassification {
            if save, editedBefore == true, edited() == false {
                return .init(status: "acted", note: "The same document window cleared its edited flag.")
            }
            if bold {
                if let before = formatBefore, let after = formatting(), before.range == after.range, before.bold != after.bold {
                    return .init(status: "acted", note: after.bold ? "The selected text is now bold." : "The selected text is no longer bold.")
                }
                return .init(status: "acted_unobserved", reason: "effect_unreadable")
            }
            if selectAll {
                let focus = source.focusedElement(pid: pid, context: context)
                let input = focus.flatMap { source.textInput($0, context: context) }
                return MacActClosedLoop.verify(.selectAll, value: input?.value, selection: input?.selection)
            }
            return MacActClosedLoop.verify(.surface(nil),
                surfaceChanged: MacWindowSurface.newWindow(pid, since: listed, known: windowsBefore, context: context),
                processGone: accessibilitySource(context: context).appInfo(pid: pid) == nil,
                transition: surface?.change(context: context))
        }
        var verdict = MacActClosedLoop.ActClassification(status: "acted_unobserved", reason: "effect_unreadable")
        let signals = MacWaitSignals(collector: collector, startedAt: performedAt)
        defer { signals.stop() }
        _ = await macSettle("menu_press", signals: signals, patience: Double(MacActClosedLoop.defaultWaitMs) / 1000,
            until: surfaceCommand ? MacActClosedLoop.navigationNotificationKinds :
                ["AXSelectedTextChanged", "AXSelectedChildrenChanged", "AXValueChanged", "AXTitleChanged"]) {
            verdict = pass()
            return verdict.status == "acted"
        }
        observation?.stop()
        let wait = MacActClosedLoop.effectWait(collector: collector, startedAt: performedAt)
        return MacControlResult(
            ok: true,
            action: "menu_press",
            output: .object([
                "pressed": .bool(true),
                "trusted": .bool(true),
                "app": app.toJSON(),
                "path": MacScreenViewTextRedaction.redactedLegendString(
                    item.display,
                    valueChars: MacMenuBar.pathChars(MacMenuBar.findPathDepth)
                ),
                "opens_submenu": item.hasSubmenu.map(JSONValue.bool) ?? .null,
                "effect": .object(["notifications": .array(wait.notifications.map(JSONValue.string))]),
            ].merging(verdict.receipt) { _, new in new }),
            error: nil,
            durationMs: Int(now().timeIntervalSince(press.started) * 1000)
        )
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
        var output: [String: JSONValue] = [
            "available": .bool(true),
            "change_count": .int(Int64(contents.changeCount)),
            "types": MacClipboardRead.typesJSON(contents.types),
            "has_non_text": .bool(MacClipboardRead.hasNonTextTypes(contents.types)),
        ]
        if contents.concealed {
            output["note"] = .string("The clipboard holds concealed content; its text is not read.")
        }
        if maxChars == 0 {
            output["has_text"] = .bool(contents.text != nil)
            output["text"] = .null
            output["chars"] = .int(Int64(contents.text?.count ?? 0))
            output["returned_chars"] = .int(0)
            output["truncated"] = .bool(!(contents.text?.isEmpty ?? true))
            output["metadata_only"] = .bool(true)
        } else if let raw = contents.text {
            let redaction = MacClipboardRead.redacted(raw)
            let cut = MacClipboardRead.truncated(redaction.text, maxChars: maxChars)
            output["has_text"] = .bool(true)
            output["text"] = .string(cut.text)
            output["chars"] = .int(Int64(redaction.text.count))
            output["truncated"] = .bool(cut.truncated)
            if cut.truncated { output["returned_chars"] = .int(Int64(cut.text.count)) }
            output["redacted"] = .bool(redaction.didRedact)
            if redaction.didRedact {
                output["redactions"] = .array(redaction.redactedLines.map { line in
                    .object(["line": .int(Int64(line.line)), "reason": .string(line.reason)])
                })
            }
        } else {
            output["has_text"] = .bool(false)
            output["text"] = .null
            output["chars"] = .int(0)
            output["truncated"] = .bool(false)
            output["redacted"] = .bool(false)
        }
        return MacControlResult(
            ok: true,
            action: "clipboard_read",
            output: .object(output),
            error: nil,
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        )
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
                guard let startedAtUptime, let inputAge = MacPersonInput.idleAtLeast(),
                      inputAge > ProcessInfo.processInfo.systemUptime - startedAtUptime else { return nil }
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
        return MacControlResult(
            ok: true,
            action: "clipboard_write",
            output: .object([
                "written": .bool(true),
                "chars": .int(Int64(text.count)),
                "verified": .bool(readBack?.text == text),
                "change_count": readBack.map { .int(Int64($0.changeCount)) } ?? .null,
            ]),
            error: nil,
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        )
    }
}

private final class MenuPressState {
    let started: Date
    let now: @Sendable () -> Date
    var validationOpened = false
    var pressed = false

    init(started: Date, now: @escaping @Sendable () -> Date) {
        self.started = started
        self.now = now
    }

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
    func driftRefusal() -> MacControlResult {
        refuse("menu_path_drifted", "The menu changed, so the selected command was not pressed. Read the menu again.")
    }

    func revalidationRefusal(_ resolution: MacAXPidResolution) -> MacControlResult {
        if case .unavailable(let detail) = resolution { return refuse("ax_evidence_unavailable", detail) }
        return driftRefusal()
    }
}
