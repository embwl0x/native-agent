import Foundation
import NativeAgentShared
// Blueprint: | `MacFourVerbs+TargetResolution.swift` | `MacFourVerbs`: Exact names, ordinals and visible main-content scroll targets; a dismiss with no name, or aimed at a region, is aimed at the surface in front; nested matches of one name are one thing, the innermost; a press that still matches several controls asks among the controls alone; part of a name finds a thing for scroll, hover and move, and every other verb needs the whole name; `nearest` orders what is offered for a name by shared words, wherever it stands, and never chooses |

extension MacFourVerbs {

    enum Resolution {
        case hit(ActTarget)
        case ambiguous([ActTarget])
        case none(nearest: [String])
    }

    static func resolve(_ target: String, among targets: [ActTarget], actionable: Bool = true, pressing: Bool = false,
                        physical: Bool = false) -> Resolution {
        func miss(_ name: String) -> Resolution { .none(nearest: physical ? nearest(to: name, among: targets) : []) }

        if let words = symbolAliasWords(target) {
            let raw = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !targets.contains(where: { !$0.isSupplemental && ($0.label ?? "").lowercased() == raw }) {
                let aliased = targets.filter { !$0.isSupplemental && words.contains(normalize($0.label ?? "")) }
                if aliased.count == 1 { return .hit(aliased[0]) }
                if aliased.count > 1 { return .ambiguous(aliased) }
            }
        }
        let asHandle = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if !asHandle.isEmpty, let byHandle = targets.first(where: { $0.handle == asHandle && !$0.isPositional }) { return .hit(byHandle) }
        let hint = roleHint(in: target)
        let identityTarget = stripWithinTargetAimQualifier(target)
        let qualifier = trailingRoleQualifier(in: identityTarget)
        let needle = qualifier?.label ?? normalize(stripRoleWords(identityTarget))
        guard !needle.isEmpty || hint != nil else { return miss("") }

        let controlKinds: Set<String> = ["button", "link", "radio", "tab", "checkbox", "menu item"]

        func narrow(_ matches: [ActTarget], respectingQualifier: Bool = true) -> Resolution? {
            let candidates = respectingQualifier && qualifier != nil
                ? matches.filter { $0.kind == qualifier?.kind }
                : matches
            guard !candidates.isEmpty else { return nil }
            if candidates.count == 1 { return .hit(candidates[0]) }
            if let hint {
                let byRole = candidates.filter { $0.kind == hint }
                if byRole.count == 1 { return .hit(byRole[0]) }
                if byRole.count > 1 { return tiebreak(byRole).map { .hit($0) } ?? .ambiguous(byRole) }
            }
            if let hit = tiebreak(candidates) { return .hit(hit) }
            let reachable = candidates.filter { controlKinds.contains($0.kind) }
            return pressing && reachable.count > 1 ? .ambiguous(reachable) : .ambiguous(candidates)
        }

        func tiebreak(_ candidates: [ActTarget]) -> ActTarget? {
            let spans = candidates.map { candidate -> Int in
                let label = normalize(candidate.label ?? "")
                guard !label.isEmpty, !needle.isEmpty else { return 0 }
                if label.contains(needle) { return needle.count }
                return needle.contains(label) ? label.count : 0
            }
            if let best = spans.max(), best > 0, spans.filter({ $0 == best }).count == 1,
               let index = spans.firstIndex(of: best) {
                return candidates[index]
            }
            let controls = controlKinds
            let plain: Set<String> = ["text", "group", "window", "web area", "sheet"]
            let presses = candidates.filter { $0.actions.contains("AXPress") }
            if pressing, presses.count == 1, candidates.allSatisfy({
                $0 == presses[0] || plain.contains($0.kind) || $0.regionOnly
                    || ($0.kind == presses[0].kind && $0.actions.isEmpty && $0.frame == nil)
            }) { return presses[0] }
            let picked = candidates.filter { controls.contains($0.kind) }
            let windows = candidates.filter { $0.kind == "window" }
            if picked.isEmpty, windows.count == 1 {
                let window = windows[0]
                let title = normalize(window.label ?? "")
                let repeats = candidates.allSatisfy { candidate in
                    guard candidate != window else { return true }
                    guard normalize(candidate.label ?? "") == title else { return false }
                    guard let root = window.sourceAXPath, let path = candidate.sourceAXPath else { return true }
                    return path.count > root.count && path.starts(with: root)
                }
                if !title.isEmpty, repeats { return window }
            }
            if picked.count == 1, candidates.allSatisfy({
                controls.contains($0.kind) || plain.contains($0.kind) || (actionable && $0.regionOnly)
            }) { return picked[0] }
            guard Set(candidates.map { normalize($0.label ?? "") }).count == 1 else { return nil }
            func within(_ inner: ActTarget, _ outer: ActTarget) -> Bool {
                if let path = inner.sourceAXPath, let root = outer.sourceAXPath {
                    return path.count > root.count && path.starts(with: root)
                }
                guard let a = inner.frame, let b = outer.frame, a != b else { return false }
                return a.x >= b.x && a.y >= b.y && a.x + a.w <= b.x + b.w && a.y + a.h <= b.y + b.h
            }
            let innermost = candidates.filter { candidate in !candidates.contains { $0 != candidate && within($0, candidate) } }
            guard innermost.count == 1,
                  candidates.allSatisfy({ $0 == innermost[0] || within(innermost[0], $0) }) else { return nil }
            return innermost[0]
        }

        if hint == nil, qualifier == nil, let number = Int(needle) {
            if let hit = narrow(targets.filter {
                !$0.isSupplemental && $0.ordinal == nil && normalize($0.label ?? "") == needle
            }) {
                return hit
            }
            if let hit = narrow(targets.filter { $0.ordinal == number }) { return hit }
        }

        func ordinalHit() -> Resolution? {
            guard let address = ordinalAddress(in: target), address.label == nil else { return nil }
            return narrow(targets.filter { isNumbered(address, $0) })
                ?? narrow(targets.filter { $0.kind == address.kind && $0.roleOrdinal == address.ordinal })
        }
        let words = needle.split(separator: " ")
        if words.count == 2, ordinalNouns.contains(String(words[0])), Int(words[1]) != nil,
           let hit = ordinalHit() {
            return hit
        }

        if let hint, normalize(target) == hint,
           let hit = narrow(targets.filter { $0.kind == hint }) {
            return hit
        }

        let normalizedTarget = normalize(identityTarget)
        let exactTarget = exactName(target)
        if let hit = narrow(targets.filter {
            let label = exactName($0.label ?? "")
            return !label.isEmpty && label == exactTarget
        }, respectingQualifier: false) { return hit }
        if let hit = narrow(targets.filter { candidate in
            candidate.aliases.contains { normalize($0) == normalizedTarget }
        }, respectingQualifier: false) {
            return hit
        }

        if let address = ordinalAddress(in: identityTarget), let label = address.label {
            if let hit = narrow(targets.filter { isNumbered(address, $0) && isLabeled(address, $0) }, respectingQualifier: false) { return hit }
            if address.leads { return miss(label) }
        }

        if let hit = narrow(targets.filter { normalize($0.label ?? "") == needle && !needle.isEmpty && answers(target, $0) }) {
            return hit
        }
        if let hit = narrow(targets.filter { !needle.isEmpty && $0.placeholder.map(normalize) == needle && answers(target, $0) }) {
            return hit
        }
        if isExactOnlyName(needle) {
            return miss(needle)
        }
        if let hit = ordinalHit() { return hit }
        let name = askedName(target)
        if let hit = narrow(targets.filter { containsName(name, $0) }) { return hit }
        return miss(needle)
    }

    static func resolve(_ target: String, among targets: [ActTarget], exactly: Bool) -> Resolution {
        let resolution = resolve(target, among: targets, physical: true)
        guard exactly, case .hit(let hit) = resolution, !hit.regionOnly, !answers(target, hit, exact: true) else { return resolution }
        return .none(nearest: [recoveryName(hit)])
    }

    static func answers(_ target: String, _ candidate: ActTarget, exact: Bool = false) -> Bool {
        if !candidate.isPositional, candidate.handle == target.trimmingCharacters(in: .whitespacesAndNewlines) { return true }
        if let words = symbolAliasWords(target), words.contains(normalize(candidate.label ?? "")) { return true }
        let identity = stripWithinTargetAimQualifier(target)
        let whole = normalize(identity)
        if candidate.aliases.contains(where: { normalize($0) == whole }) || candidate.kind == whole { return true }
        let label = exactName(candidate.label ?? "")
        if !label.isEmpty, label == exactName(target) { return true }
        if let address = ordinalAddress(in: identity) {
            let numbered = isNumbered(address, candidate) || candidate.kind == address.kind && candidate.roleOrdinal == address.ordinal
            if numbered, isLabeled(address, candidate, exact: exact) { return true }
            if address.label == nil || address.leads { return false }
        }
        let qualifier = trailingRoleQualifier(in: identity)
        if let qualifier, candidate.kind != qualifier.kind { return false }
        let asked = qualifier?.label ?? normalize(stripRoleWords(identity))
        if asked.isEmpty { return roleHint(in: identity) == candidate.kind }
        let name = askedName(target)
        return !name.isEmpty && (label == name || candidate.placeholder.map(exactName) == name
            || (!exact && !isExactOnlyName(asked) && containsName(name, candidate)))
    }

    static func containsName(_ name: String, _ candidate: ActTarget) -> Bool {
        let label = exactName(candidate.label ?? "")
        return name.count >= 3 && label != name && label.contains(name)
    }

    static func askedName(_ target: String) -> String {
        var name = exactName(withinTargetAimQualifier(target)?.target ?? target)
        for role in trailingRolePhrases {
            let suffix = name.hasSuffix(" (\(role))") ? " (\(role))" : " \(role)"
            guard name.hasSuffix(suffix) else { continue }
            name = String(name.dropLast(suffix.count))
            for article in ["the ", "a ", "an "] where name.hasPrefix(article) {
                name = String(name.dropFirst(article.count))
            }
            break
        }
        return name
    }

    static func exactName(_ text: String) -> String {
        TextNormalization.lowercasedWithCollapsedWhitespace(text)
    }

    static func bareNumberNote(_ target: String, chose candidate: ActTarget, among targets: [ActTarget]) -> String? {
        let asked = normalize(target)
        guard let number = Int(asked), candidate.ordinal != number,
              let row = targets.first(where: { $0.ordinal == number && $0 != candidate }) else { return nil }
        return """
            (\"\(asked)\" is the control named \(asked); row \(number) is \((row.label ?? "").isEmpty ? "unlabeled" : name(row)) — say \"row \(number)\" for \
            that.)
            """
    }

    static let committingVerbs = Set(MacActVerb.allCases).subtracting([.scroll, .hover])

    static let symbolAliases: [String: Set<String>] = [
        "=": ["equals", "equal"],
        "×": ["multiply", "times"], "*": ["multiply", "times"], "x": ["multiply", "times"],
        "÷": ["divide"], "/": ["divide"],
        "+": ["add", "plus"],
        "−": ["subtract", "minus"], "-": ["subtract", "minus"],
        "%": ["percent"],
        "±": ["negate", "change sign"], "+/-": ["negate", "change sign"], "+/−": ["negate", "change sign"],
        ".": ["decimal", "point", "decimal point"],
    ]

    static func symbolAliasWords(_ target: String) -> Set<String>? {
        symbolAliases[target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
    }

    static func pressMeansKey(_ target: String) -> Bool {
        if keySpec(target) != nil { return true }
        if symbolAliasWords(target) != nil { return false }
        let tokens = target.split(whereSeparator: { $0.isWhitespace }).map { $0.lowercased() }
        guard !tokens.isEmpty, (try? MacKeySyntax.parseChords(target)) != nil else { return false }
        let buttonNames: Set<String> = ["delete", "backspace", "del", "help", "home", "end"]
        return tokens.allSatisfy { $0.contains("+") || (MacKeySyntax.namedKeys[$0] != nil && !buttonNames.contains($0)) }
    }

    static func isExactOnlyName(_ needle: String) -> Bool {
        guard !needle.isEmpty else { return false }
        return needle.count <= 2 || needle.allSatisfy { $0.isNumber || $0.isPunctuation || $0.isSymbol || $0 == " " }
    }

    static func isPotentialDynamicVisualReference(_ target: String) -> Bool {
        let words = normalize(target).split(separator: " ")
        let exactRegion = words.count == 3
            && words[0] == "visual"
            && words[1] == "region"
            && Int(words[2]) != nil
        let compactObjectPhrase = (2...7).contains(words.count)
            && (words.contains("object") || words.contains("square") || words.contains("circle"))
        return exactRegion || compactObjectPhrase
    }

    static func canConfirmTemporalTurn(_ target: String, previous: [ActTarget], current: [ActTarget]) -> Bool {
        guard hasTemporalQualifier(target) else { return false }
        let appearance = normalize(target).split(separator: " ")
            .filter { $0 != "moving" && $0 != "stationary" }.joined(separator: " ")
        func identity(_ targets: [ActTarget]) -> String? {
            guard case .hit(let candidate) = resolve(appearance, among: targets),
                  candidate.physicalOnly, candidate.motionUncertain, candidate.enabled == true,
                  candidate.observedFrame != nil, let label = candidate.label, !label.isEmpty else { return nil }
            return candidate.handle + "|" + label
        }
        guard let previousID = identity(previous), let currentID = identity(current) else { return false }
        return previousID == currentID
    }

    static func hasTemporalQualifier(_ target: String) -> Bool {
        let words = normalize(target).split(separator: " ")
        return words.contains("moving") || words.contains("stationary")
    }

    static let editableKinds: Set<String> = ["text", "text area", "secure text"]

    static let bareFieldPhrases: Set<String> = [
        "field", "text field", "textfield", "search field", "search box", "search bar", "search",
        "path field", "text box", "input", "input field", "entry field", "box",
    ]

    static func bareField(_ target: String, in seen: Sighting) -> (hit: ActTarget?, candidates: [ActTarget])? {
        guard bareFieldPhrases.contains(normalize(target)) else { return nil }
        var handles = Set<String>()
        let fields = seen.targets.filter { candidate in
            !candidate.isSupplemental && candidate.enabled == true && candidate.kind != "secure text"
                && seen.editableHandles.contains(candidate.handle)
                && handles.insert(candidate.handle).inserted
        }
        if let focused = fields.first(where: {
            $0.aliases.contains("focused field") || (seen.focusPath != nil && $0.sourceAXPath == seen.focusPath)
        }) {
            return (focused, fields)
        }
        return (fields.count == 1 ? fields[0] : nil, fields)
    }

    static func typesAtFocus(_ target: String, in seen: Sighting) -> Bool {
        guard let bare = bareField(target, in: seen), bare.candidates.isEmpty else { return false }
        return seen.focusPath != nil && !seen.focusSecure
    }

    static func focusedEditableAliases(kind: String) -> [String] {
        var aliases = ["focused control", "focused field", "focused text", "focused editable control"]
        aliases.append("focused \(kind)")
        return Array(Set(aliases)).sorted()
    }

    static func resolveDismissTarget(_ target: String, among targets: [ActTarget], modal: MacLookModal?) -> Resolution {
        let unnamed = target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let named = unnamed ? Resolution.none(nearest: []) : resolve(target, among: targets)
        let aimsAtSurface = switch named {
        case .none: unnamed || matches(normalize(target), modal?.displayLabel, kind: nil)
        case .hit(let hit): hit.regionOnly
        case .ambiguous: false
        }
        guard aimsAtSurface, let modal, let inside = targets.first(where: {
            !$0.handle.isEmpty && !$0.isSupplemental && $0.sourceAXPath?.starts(with: modal.path) == true
        }) else { return named }
        return .hit(ActTarget(handle: inside.handle, label: modal.displayLabel ?? "what stands in front", kind: "sheet or dialog", ordinal: nil,
            enabled: true, frame: nil, regionOnly: true, sourceAXPath: modal.path))
    }

    static func resolveScrollTarget(_ target: String, among targets: [ActTarget], viewport: MacAXFrame? = nil) -> Resolution {
        if target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var main: ActTarget?
            var largest = 0.0
            for target in targets where target.enabled == true && target.kind != "scroll bar" && physicalScrollKinds.contains(target.kind) {
                guard let frame = visiblePortion(of: target.frame, within: viewport) else { continue }
                let area = frame.w * frame.h
                if main == nil || area > largest {
                    main = target
                    largest = area
                }
            }
            if let main { return .hit(main) }
            if let viewport {
                return .hit(ActTarget(handle: "", label: "main content", kind: "window", ordinal: nil,
                    enabled: true, frame: viewport, regionOnly: true))
            }
            return .none(nearest: [])
        }
        let phrase = normalize(target)
        for kind in physicalScrollKinds.sorted(by: { $0.count > $1.count })
        where phrase.contains(normalize(kind)) {
            let matches = targets.filter { $0.kind == kind }
            if matches.count == 1, let match = matches.first { return .hit(match) }
            if matches.count > 1 {
                let name = phrase.replacingOccurrences(of: normalize(kind), with: " ")
                    .split(separator: " ").joined(separator: " ")
                let named = name.isEmpty ? [] : matches.filter { normalize($0.label ?? "").contains(name) }
                if named.count == 1, let match = named.first { return .hit(match) }
                return .ambiguous(named.count > 1 ? named : matches)
            }
        }
        return resolve(target, among: targets, actionable: false)
    }

    public static func isScrollVerb(_ raw: String) -> Bool { parseVerb(raw).0 == "scroll" }

    struct Offer {
        let said: String
        let words: String
        var place: MacKnownControl.Place? = nil

        func shared(with asked: [Substring]) -> Int {
            let own = words.split(separator: " ")
            return asked.reduce(0) { sum, word in
                if own.contains(word) { return sum + word.count }
                let stems = own.filter { $0.hasPrefix(word) || word.hasPrefix($0) }.map { min($0.count, word.count) }
                return sum + (stems.filter { $0 > 3 }.max() ?? 0)
            }
        }
    }

    static func offerWords(_ target: String) -> String {
        let identity = stripWithinTargetAimQualifier(target)
        return trailingRoleQualifier(in: identity)?.label ?? normalize(stripRoleWords(identity))
    }

    static func nearest(to needle: String, among targets: [ActTarget], ways: MacControlWays? = nil, beyond: [Offer] = [], limit: Int = 8) -> [String] {
        let wantsScrollBar = needle.contains("scroll")
        let here = targets.compactMap { candidate -> Offer? in
            guard let label = candidate.label, !label.isEmpty, wantsScrollBar || !isScrollBarPart(candidate) else { return nil }
            return Offer(said: recoveryName(candidate), words: normalize(label))
        }
        let asked = needle.split(separator: " ")
        let hidden = ways?.places.map { Offer(said: $0.name, words: normalize($0.name), place: $0) } ?? []
        var scored: [(offer: Offer, order: (Int, Int, Int, Int))] = []
        for (at, offer) in (here + hidden + beyond).enumerated() {
            let shared = offer.shared(with: asked)
            guard asked.isEmpty || shared > (at < here.count ? 0 : 2) else { continue }
            let initial = offer.words.first == needle.first ? 0 : 1
            scored.append((offer, (-shared, initial, shared > 0 ? offer.words.count : 0, scored.count)))
        }
        var seen: Set<String> = []
        var result: [String] = []
        for (offer, _) in scored.sorted(by: { $0.order < $1.order }) {
            if let place = offer.place, let ways {
                result.append(ways.direction(ways.way(to: place)))
            } else if seen.insert(offer.said).inserted {
                result.append(offer.said)
            }
            if result.count == limit { break }
        }
        return result
    }

    static func isScrollBarPart(_ candidate: ActTarget) -> Bool {
        if ["scroll bar", "valueindicator"].contains(candidate.kind) { return true }
        guard let label = candidate.label?.trimmingCharacters(in: .whitespaces),
              let value = Double(label), (0...1).contains(value),
              let dot = label.firstIndex(of: ".") else { return false }
        return label[label.index(after: dot)...].count >= 4
    }

    static func matches(_ needle: String, _ label: String?, kind: String?) -> Bool {
        if let kind, normalize(kind) == needle { return true }
        guard let label else { return false }
        let normalized = normalize(label)
        guard !normalized.isEmpty, !needle.isEmpty else { return false }
        return normalized.contains(needle) || needle.contains(normalized)
    }

    static func normalize(_ text: String) -> String {
        var value = text.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,:;!?\"'…"))
            .replacingOccurrences(of: "(", with: " ")
            .replacingOccurrences(of: ")", with: " ")
        for article in ["the ", "a ", "an "] where value.hasPrefix(article) {
            value = String(value.dropFirst(article.count))
        }
        return value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static let roleWords: [String: String] = {
        var out: [String: String] = [:]
        for name in Set(MacScreenRender.kindNames.values) { out[name] = name }
        for name in Set(MacPerceptionCompiler.landmarkKinds.values) { out[name] = name }
        out["field"] = "text"
        out["textfield"] = "text"
        out["icon"] = "button"
        out["window"] = "window"
        return out
    }()

    private static let trailingRolePhrases = roleWords.keys.sorted {
        $0.count == $1.count ? $0 < $1 : $0.count > $1.count
    }

    static func trailingRoleQualifier(in phrase: String) -> (label: String, kind: String)? {
        let normalized = normalize(phrase)
        for role in trailingRolePhrases where normalized.hasSuffix(" " + role) {
            guard let kind = roleWords[role] else { continue }
            return (normalize(String(normalized.dropLast(role.count))), kind)
        }
        return nil
    }

    static func roleHint(in phrase: String) -> String? {
        let words = normalize(phrase).split(separator: " ").map(String.init)
        if words.count >= 2 {
            for index in 0..<(words.count - 1) {
                if let hit = roleWords[words[index] + " " + words[index + 1]] { return hit }
            }
        }
        for word in words.reversed() {
            if let hit = roleWords[word] { return hit }
        }
        return nil
    }

    static func stripRoleWords(_ phrase: String) -> String {
        var words = normalize(phrase).split(separator: " ").map(String.init)
        while let last = words.last, roleWords[last] != nil, words.count > 1 {
            words.removeLast()
        }
        return words.joined(separator: " ")
    }

    static func stripWithinTargetAimQualifier(_ phrase: String) -> String {
        withinTargetAimQualifier(phrase)?.target ?? normalize(phrase)
    }

    private static func withinTargetAimQualifier(_ phrase: String) -> (target: String, words: Set<String>)? {
        let normalized = normalize(phrase)
        guard let separator = normalized.range(of: " of ") else { return nil }
        let qualifier = String(normalized[..<separator.lowerBound])
            .replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let singles: Set<String> = ["left side", "right side", "top", "upper part",
                                    "bottom", "lower part", "center", "centre", "middle"]
        let diagonal = qualifier.count >= 2 && qualifier.count <= 3
            && ["top", "upper", "bottom", "lower"].contains(qualifier[0])
            && ["left", "right"].contains(qualifier[1])
            && (qualifier.count == 2 || ["corner", "part", "side"].contains(qualifier[2]))
        guard diagonal || singles.contains(qualifier.joined(separator: " ")) else { return nil }
        let target = normalize(String(normalized[separator.upperBound...]))
        guard !target.isEmpty else { return nil }
        return (target, Set(qualifier))
    }

    private static func aimWords(in phrase: String) -> Set<String> {
        withinTargetAimQualifier(phrase)?.words
            ?? Set(normalize(phrase).split(separator: " ").map(String.init))
    }

    static let ordinalNouns: Set<String> = ["row", "item", "cell", "line", "no", "number", "#"]

    struct OrdinalAddress {
        let kind: String?
        let ordinal: Int
        let label: String?
        let leads: Bool
    }

    static func ordinalAddress(in phrase: String) -> OrdinalAddress? {
        let marks: Set<String> = ["#", "no", "number"]
        let words = normalize(phrase).replacingOccurrences(of: "#", with: "# ").split(separator: " ").map(String.init)
        func address(_ noun: ArraySlice<String>, _ number: String, label: ArraySlice<String>, leads: Bool) -> OrdinalAddress? {
            guard let ordinal = Int(number) else { return nil }
            let named = noun.count > 1 && marks.contains(noun.last ?? "") ? noun.dropLast() : noun
            let phrase = named.joined(separator: " ")
            guard noun.isEmpty || ordinalNouns.contains(phrase) || roleWords[phrase] != nil else { return nil }
            return OrdinalAddress(kind: roleWords[phrase], ordinal: ordinal, label: label.isEmpty ? nil : label.joined(separator: " "), leads: leads)
        }
        guard let last = words.last else { return nil }
        if let whole = address(words.dropLast(), last, label: [], leads: false) { return whole }
        for length in stride(from: min(4, words.count - 2), through: 1, by: -1) {
            if let leading = address(words[..<length], words[length], label: words[(length + 1)...], leads: true) { return leading }
        }
        for start in 1..<max(1, words.count - 1) {
            if let trailing = address(words[start..<(words.count - 1)], last, label: words[..<start], leads: false) { return trailing }
        }
        return nil
    }

    static func isNumbered(_ address: OrdinalAddress, _ candidate: ActTarget) -> Bool {
        address.kind == nil || address.kind == "row" ? candidate.ordinal == address.ordinal
            : candidate.kind == address.kind && candidate.roleOrdinal == address.ordinal
    }

    static func isLabeled(_ address: OrdinalAddress, _ candidate: ActTarget, exact: Bool = false) -> Bool {
        guard let asked = address.label else { return true }
        if normalize(candidate.label ?? "") == asked { return true }
        let label = exactName(candidate.label ?? "")
        guard !exact, label.hasPrefix(asked) else { return false }
        let suffix = label.dropFirst(asked.count)
        return [" - ", " (", ":"].contains { suffix.hasPrefix($0) } || suffix.first?.isNumber == true
    }

    static func nextRoleOrdinal(for kind: String, among targets: [ActTarget]) -> Int {
        (targets.compactMap { target in
            target.kind == kind ? target.roleOrdinal : nil
        }.max() ?? 0) + 1
    }

    static func name(_ candidate: ActTarget) -> String {
        if let label = candidate.label, !label.isEmpty { return "\"\(label)\"" }
        if let ordinal = candidate.ordinal { return "row \(ordinal)" }
        return "that \(candidate.kind)"
    }

    static func recoveryName(_ candidate: ActTarget) -> String {
        let address = candidate.ordinal.map { "row \($0)" }
            ?? candidate.roleOrdinal.map { "\(candidate.kind) \($0)" }
        guard let address else { return name(candidate) }
        if let label = candidate.label, !label.isEmpty { return "\(address) \"\(label)\"" }
        return address
    }

    static func spokenName(_ candidate: ActTarget, requestedAs target: String) -> String {
        let requested = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let identity = normalize(stripWithinTargetAimQualifier(requested))
        if !requested.isEmpty,
           candidate.aliases.contains(where: { normalize($0) == identity }) {
            return "\"\(requested)\""
        }
        return name(candidate)
    }

    static func safeAimPoint(for target: ActTarget, in frame: MacAXFrame,
                            describedBy phrase: String) -> MacPointerPosition? {
        let identity = normalize(phrase)
        let phrase = target.aliases.contains { normalize($0) == identity } ? "" : phrase
        let aim = aimPoint(in: frame, describedBy: phrase)
        guard let preferred = MacPointerPosition(x: aim.x, y: aim.y) else { return nil }
        let words = aimWords(in: phrase)
        let spatialWords: Set<String> = ["left", "right", "top", "upper", "bottom", "lower", "center", "centre", "middle"]
        return MacRegionAim.point(in: frame, preferred: preferred, excluding: target.excludedFrames,
                                  allowAlternate: target.regionOnly && words.isDisjoint(with: spatialWords))
    }

    static func aimPoint(in frame: MacAXFrame, describedBy phrase: String) -> (x: Double, y: Double) {
        let words = aimWords(in: phrase)
        let xRatio = words.contains("left") ? 0.25 : words.contains("right") ? 0.75 : 0.5
        let yRatio = words.contains("top") || words.contains("upper")
            ? 0.25
            : (words.contains("bottom") || words.contains("lower") ? 0.75 : 0.5)
        return (frame.x + frame.w * xRatio, frame.y + frame.h * yRatio)
    }

    static func visiblePortion(of frame: MacAXFrame?, within viewport: MacAXFrame?) -> MacAXFrame? {
        guard let frame else { return nil }
        guard let viewport else { return frame }
        let x = max(frame.x, viewport.x)
        let y = max(frame.y, viewport.y)
        let right = min(frame.x + frame.w, viewport.x + viewport.w)
        let bottom = min(frame.y + frame.h, viewport.y + viewport.h)
        guard right > x, bottom > y else { return nil }
        return MacAXFrame(x: x, y: y, w: right - x, h: bottom - y)
    }

}
