import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MacScreenPageCompiler+PageCompilation.swift` | Snapshot indexes, captions, editor coverage and control recognition in reading order |

extension MacScreenPageCompiler {
    final class PageCompilation {
        let snapshot: MacAXTreeSnapshot
        let percept: MacLookPercept
        let frameID: String
        let isFront: Bool
        let menuReading: MacMenuBar.Reading?
        let settableAttributes: (MacAXNode) -> [String]
        let bundle: String
        let corner: SenseCorner
        let ordered: [MacAXNode]
        let words: [[Int]: (title: String?, value: String?)]
        let indexByPath: [[Int]: Int]
        let subtreeEnds: [Int]
        var controls: [[Int]: MacLookAffordance]
        let webAreas: [MacAXNode]
        let webPaths: [[Int]]
        var readingOrder: [MacAXNode] = []
        var consumed: Set<[Int]> = []
        var things: [NativeThing] = []
        var rows: [Row] = []
        var appName = ""
        var windowTitle: String?
        var shellStarted = false
        var ancestorsByPath: [[Int]: [MacAXNode]] = [:]
        var captions: [[Int]: String] = [:]
        var captionPaths: [[Int]: Set<[Int]>] = [:]
        var captionText: Set<[Int]> = []
        let activationActions: Set<String> = ["AXPress", "AXOpen", "AXShowMenu"]
        let labelOwners = MacPerceptionCompiler.controlRoles.union(["AXSwitch"])
        let checkableRoles: Set<String> = ["AXCheckBox", "AXRadioButton", "AXSwitch"]
        enum EditorReading { case structured, aggregate, unreadable }
        var editorReadings: [[Int]: EditorReading] = [:]
        var compositeRows: [[Int]: MacAXNode] = [:]
        var rowIdentities: [[Int]: String] = [:]
        var namedStates: [[Int]: String] = [:]
        var rowRelatedNames: [[Int]: [String]] = [:]
        var controlNames: [[Int]: String] = [:]
        var documentTitles: [[Int]: String] = [:]
        var statusGroups: Set<String> = []
        var itemSections: Set<[Int]> = []
        var cardHeadings: [[Int]: MacAXNode] = [:]

        init(_ reading: MacPerceptionCompiler.Reading, redactedNodes: [JSONValue]?, percept: MacLookPercept, frameID: String, isFront: Bool,
             menuReading: MacMenuBar.Reading?, settableAttributes: @escaping (MacAXNode) -> [String]) {
            self.snapshot = reading.snapshot
            self.percept = percept
            self.frameID = frameID
            self.isFront = isFront
            self.menuReading = menuReading
            self.settableAttributes = settableAttributes
            let bundle = percept.app?.bundleIdentifier ?? "*"
            let corner = SenseCorner.app(bundleID: bundle)
            let ordered = reading.ordered
            var words: [[Int]: (title: String?, value: String?)] = [:]
            if let redactedNodes {
                for (node, json) in zip(reading.snapshot.nodes, redactedNodes) {
                    guard case .object(let fields) = json else { continue }
                    words[node.path] = (display(fields["title"]), display(fields["value"]))
                }
            } else {
                for node in reading.snapshot.nodes {
                    let text = MacScreenViewTextRedaction.redactedNodeText(node, valueChars: .max, context: reading.secretContext)
                    words[node.path] = (display(text.title), display(text.value))
                }
            }
            let indexByPath = Dictionary(ordered.indices.lazy.map { (ordered[$0].path, $0) }, uniquingKeysWith: { first, _ in first })
            var subtreeEnds = Array(repeating: ordered.count, count: ordered.count)
            var open: [Int] = []
            for (index, node) in ordered.enumerated() {
                while let previous = open.last, !node.path.starts(with: ordered[previous].path) {
                    subtreeEnds[previous] = index
                    open.removeLast()
                }
                open.append(index)
            }
            let controls = Dictionary(percept.affordances.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            let webAreas = ordered.filter { $0.attributes.role == "AXWebArea" }
            let webPaths = webAreas.map(\.path)
            self.bundle = bundle
            self.corner = corner
            self.ordered = ordered
            self.words = words
            self.indexByPath = indexByPath
            self.subtreeEnds = subtreeEnds
            self.controls = controls
            self.webAreas = webAreas
            self.webPaths = webPaths
        }
        func descendants(_ node: MacAXNode) -> ArraySlice<MacAXNode> {
            guard let index = indexByPath[node.path] else { return [] }
            return ordered[(index + 1)..<subtreeEnds[index]]
        }
        func inPage(_ node: MacAXNode) -> Bool { webPaths.contains { node.path.starts(with: $0) } }
        func ancestors(_ path: [Int]) throws -> [MacAXNode] {
            guard let ancestors = ancestorsByPath[path] else {
                throw MacAccessibilityReader.NativeReadFailure(
                    detail: "Screen page compiler fault: missing ancestry index entry for path \(path).")
            }
            return ancestors
        }
        func same(_ lhs: String?, _ rhs: String?) -> Bool {
            guard let lhs, let rhs else { return false }
            return lhs.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                == rhs.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        func names(_ text: String, owner: String) -> Bool {
            let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let owner = owner.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !owner.isEmpty else { return false }
            var start = text.startIndex
            while let range = text.range(of: owner, range: start..<text.endIndex) {
                let left = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
                let right = range.upperBound == text.endIndex ? nil : text[range.upperBound]
                if !(left?.isLetter == true || left?.isNumber == true),
                   !(right?.isLetter == true || right?.isNumber == true) { return true }
                start = range.upperBound
            }
            return false
        }
        func representedByControl(_ text: String, path: [Int]) throws -> Bool {
            try ancestors(path).contains { ancestor in
                guard let control = controls[ancestor.path] else { return false }
                return try same(text, controlLabel(ancestor)) || same(text, display(control.valueJSON))
            }
        }
        func readable(_ text: String) -> Bool {
            !TextNormalization.collapseWhitespace(text).isEmpty && !text.allSatisfy { $0.isWhitespace || "•◦‣⁃".contains($0) }
        }
        func ownName(_ node: MacAXNode) -> String? {
            MacScreenPageCompiler.ownName(node.attributes, text: words[node.path]?.title ?? words[node.path]?.value)
        }
        func staticRuns(_ node: MacAXNode) throws -> [MacAXNode] {
            let leaves = try descendants(node).filter { child in
                try child.attributes.role == "AXStaticText"
                    && !descendants(child).contains { $0.attributes.role == "AXStaticText" }
                    && !ancestors(child.path).prefix(while: { $0.path != node.path }).contains {
                        $0.attributes.role == "AXWebArea" || $0.attributes.role == "AXImage"
                            || (controls[$0.path] != nil && !["AXGroup", "AXStaticText"].contains($0.attributes.role))
                    }
            }
            return distinctTextNodes(leaves)
        }
        func distinctTextNodes(_ nodes: [MacAXNode]) -> [MacAXNode] {
            var paths = Set<[Int]>()
            var names: [MacAXFrame: Set<String?>] = [:]
            return nodes.filter { leaf in
                guard !paths.contains(leaf.path) else { return false }
                if let frame = leaf.attributes.frame, frame.w > 0, frame.h > 0,
                   !names[frame, default: []].insert(ownName(leaf)).inserted { return false }
                paths.insert(leaf.path)
                return true
            }
        }
        func runText(_ nodes: [MacAXNode]) -> String? {
            let parts = nodes.compactMap { ownName($0) }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }
        func controlLabel(_ node: MacAXNode) throws -> String? {
            guard !node.attributes.labelUnreadable else { return nil }
            guard let control = controls[node.path] else { return nil }
            if let caption = captions[node.path] { return caption }
            let kind = MacScreenRender.kindName(role: node.attributes.role)
            let displayedLabel = node.attributes.titleIsHelp ? words[node.path]?.title : display(control.labelJSON)
            if let label = displayedLabel, readable(label),
               label != node.attributes.role, label != kind {
                let runs = try staticRuns(node)
                let parts = runs.compactMap(ownName)
                if parts.count > 1, same(label, parts.first), let text = runText(runs) { return text }
                return TextNormalization.collapseWhitespace(label)
            }
            if let subrole = node.attributes.subrole,
               ["AXCloseButton", "AXMinimizeButton", "AXZoomButton"].contains(subrole) {
                return MacScreenRender.kindName(role: String(subrole.dropLast("Button".count)))
            }
            return try runText(staticRuns(node))
        }
        func headingText(_ node: MacAXNode) throws -> String? {
            let parts = try staticRuns(node).compactMap(ownName)
            if !parts.isEmpty {
                return parts.joined(separator: " ")
            }
            guard !descendants(node).contains(where: { controls[$0.path] != nil }),
                  let title = words[node.path]?.title, readable(title) else { return nil }
            return TextNormalization.collapseWhitespace(title)
        }
        func unnamedName(_ node: MacAXNode) -> String? {
            if let kind = unnamedInputKind(node.attributes.role) { return kind }
            guard labelOwners.contains(node.attributes.role), controls[node.path]?.enabled == true,
                  node.attributes.actions.contains("AXPress") else { return nil }
            return "(unnamed \(MacScreenRender.kindName(role: node.attributes.role)))"
        }
        func documentName(_ area: MacAXNode, number: Int) throws -> String {
            func sectionText(_ text: String?) -> String? {
                guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !text.allSatisfy({ $0.isNumber || $0.isWhitespace }) else { return nil }
                return text
            }
            let editors = descendants(area).filter {
                $0.attributes.role == "AXDocument" || editorReadings[$0.path] != nil
            }
            let titleNamesEditor = editors.contains { same(words[area.path]?.title, words[$0.path]?.title) }
            if let title = sectionText(words[area.path]?.title), !same(title, windowTitle), !titleNamesEditor {
                let components = title.split(separator: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                if components.count < 2 || Set(components).count > 1 { return title }
            }
            let ownDocument = try descendants(area).filter { child in
                try child.attributes.role != "AXWebArea"
                    && ancestors(child.path).first(where: { $0.attributes.role == "AXWebArea" })?.path == area.path
            }
            let contentTitle = try ownDocument.first(where: { $0.attributes.role == "AXHeading" }).flatMap(headingText)
                ?? editors.compactMap { words[$0.path]?.value?.components(separatedBy: .newlines).first(where: readable) }.first
            if titleNamesEditor, let title = sectionText(words[area.path]?.title),
               contentTitle.map({ names(title, owner: $0) }) == true {
                return title
            }
            if let contentTitle {
                for scope in try ancestors(area.path) {
                    let candidates = descendants(scope).filter {
                        ["AXWebArea", "AXDocument", "AXButton", "AXPopUpButton"].contains($0.attributes.role)
                            && !($0.path.starts(with: area.path))
                    }.compactMap { candidate -> String? in
                        guard let title = words[candidate.path]?.title, !title.contains("\n"),
                              let range = title.range(of: contentTitle) else { return nil }
                        let prefix = title[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                        guard prefix.isEmpty || prefix.last.map({ ",|·:".contains($0) }) == true else { return nil }
                        return String(title[range.lowerBound...])
                    }
                    let distinct = Set(candidates)
                    if distinct.count == 1, let title = distinct.first { return title }
                    if !distinct.isEmpty { break }
                }
            }
            if titleNamesEditor, let enclosing = try ancestors(area.path).first(where: {
                $0.attributes.role == "AXWebArea" && sectionText(words[$0.path]?.title) != nil
                    && !same(words[$0.path]?.title, words[area.path]?.title)
            }), let title = sectionText(words[enclosing.path]?.title) { return title }
            for heading in ownDocument where heading.attributes.role == "AXHeading" {
                if let text = try sectionText(headingText(heading)) {
                    return text
                }
            }
            if let landmark = ownDocument.first(where: {
                MacPerceptionCompiler.landmarkKinds[$0.attributes.role] != nil && sectionText(words[$0.path]?.title) != nil
            }), let title = words[landmark.path]?.title { return title }
            if let text = try ownDocument.first(where: {
                try $0.attributes.role == "AXStaticText" && sectionText(words[$0.path]?.value ?? words[$0.path]?.title) != nil
                    && !ancestors($0.path).prefix(while: { $0.path != area.path }).contains { controls[$0.path] != nil }
            })
                .flatMap({ words[$0.path]?.value ?? words[$0.path]?.title }) {
                return text.components(separatedBy: .newlines).first { !$0.isEmpty } ?? text
            }
            if let landmark = ownDocument.first(where: { MacPerceptionCompiler.landmarkKinds[$0.attributes.role] != nil }),
               let kind = MacPerceptionCompiler.landmarkKinds[landmark.attributes.role] { return kind.capitalized }
            return "Page \(number)"
        }
        func rowStates(_ node: MacAXNode, label: String?) throws -> [String] {
            guard ["AXButton", "AXLink"].contains(node.attributes.role) else { return [] }
            var states = try descendants(node).filter { child in
                guard ["AXImage", "AXGroup"].contains(child.attributes.role), controls[child.path] == nil else { return false }
                if try child.attributes.role == "AXImage" || staticRuns(child).isEmpty { return true }
                guard let related = rowRelatedNames[node.path], let state = ownName(child),
                      label.map({ names($0, owner: state) }) == true else { return false }
                return related.allSatisfy { !names($0, owner: state) }
            }.compactMap(ownName).filter { !same($0, label) }
            if let state = namedStates[node.path] { states.append(state) }
            if let state = controls[node.path]?.state { states.append(state) }
            if !node.attributes.valueIsHelp, let value = display(controls[node.path]?.valueJSON), !same(value, label) { states.append(value) }
            return states
        }
        func identity(_ node: MacAXNode, states: [String]) -> String {
            if let name = rowIdentities[node.path] { return name }
            var name = controlNames[node.path] ?? MacScreenRender.kindName(role: node.attributes.role)
            if node.attributes.role == "AXLink" { name = name.trimmingCharacters(in: CharacterSet(charactersIn: ",")) }
            guard !states.isEmpty else { return name }
            for state in states {
                let pattern = "(?i)(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: state) + "(?![\\p{L}\\p{N}])"
                name = name.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            }
            let nameParts = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: " ·,:;–—-()[]"))
            return nameParts.isEmpty ? controlNames[node.path] ?? name : nameParts
        }
        func controlRow(_ node: MacAXNode, inlineName: String? = nil, extraDetails: [String] = [], related: [MacAXNode] = [],
            includeValue: Bool = true) throws -> String {
            guard let control = controls[node.path] else { return "" }
            let a = node.attributes
            let kind = MacScreenRender.kindName(role: a.role)
            let label = try controlLabel(node)
            let states = try rowStates(node, label: label)
            let name = identity(node, states: states)
            var details = extraDetails + states
            if includeValue, !a.valueIsHelp, let value = display(control.valueJSON), !same(value, label) { details.append(value) }
            if let state = control.state { details.append(state) }
            if control.enabled == false { details.append("disabled") }
            if control.enabled == nil { details.append("enabled state unavailable") }
            if control.selected == true { details.append("selected") }
            if percept.focus?.path == node.path {
                details.append("focused")
                let disclosure = control.labelSource == "value" ? control.labelJSON : control.valueJSON
                if !control.secret, case .string? = disclosure, let range = a.selectionRange, range.length > 0,
                   let text = a.value, let span = Range(range, in: text),
                   let shown = display(MacScreenViewTextRedaction.redactedLegendString(String(text[span]), valueChars: 120)) {
                    details.append("selected \u{201C}" + shown + "\u{201D}")
                }
            }
            if control.secret { details.append("secure") }
            var target: [String: JSONValue] = ["app": .string(bundle), "frame_id": .string(frameID),
                "handle": .string(control.handle)]
            var verbs = control.enabled == true ? SenseScreenThings.verbs(role: a.role, actions: a.actions,
                settable: SenseScreenThings.editableRoles.contains(a.role) ? settableAttributes(node) : []) : []
            if control.enabled == true, a.actions.contains("AXOpen") {
                verbs.insert("open", at: a.actions.contains("AXPress") ? 1 : 0)
            }
            verbs = MacFourVerbs.offeredVerbs(verbs)
            var activations: [String: JSONValue] = [:]
            var printedVerbs = verbs
            for child in related {
                guard let action = controls[child.path], let label = try controlLabel(child) else { continue }
                if action.enabled != true {
                    details.append(label + (action.enabled == false ? ": disabled" : ": enabled state unavailable"))
                    continue
                }
                let verb = TextNormalization.collapseWhitespace(label)
                let activation = child.attributes.actions.contains("AXPress") ? "press"
                    : child.attributes.actions.contains("AXOpen") ? "open" : nil
                guard let activation, !verbs.contains(verb), activations[verb] == nil else { continue }
                activations[verb] = .object(["handle": .string(action.handle), "verb": .string(activation)])
                verbs.append(verb)
                printedVerbs.append(verb + (activation == "open" ? " (open)" : "") + " [\(action.handle)]")
            }
            if !activations.isEmpty { target["__sense_screen_activations"] = .object(activations) }
            let address = try JSONValue.object(target).serialize(pretty: false)
            var seenDetails: Set<String> = []
            details = details.filter { seenDetails.insert(TextNormalization.collapseWhitespace($0).lowercased()).inserted }
            let detail = details.isEmpty ? nil : details.joined(separator: "; ")
            things.append(NativeThing(name: name, kind: kind, address: address, detail: detail, verbs: verbs))
            let printedName = inlineName ?? (name + (label == nil ? "" : " (\(kind))"))
            return (printedName.isEmpty ? "" : printedName + " ") + "[\(SenseScreenThings.printed(address))]"
                + (detail.map { ": " + $0 } ?? "")
                + (printedVerbs.isEmpty ? "" : " · " + printedVerbs.joined(separator: ", "))
        }
        func sectionName(_ node: MacAXNode) -> String? {
            MacScreenPageCompiler.sectionName(node.attributes, name: ownName(node))
                ?? (itemSections.contains(node.path) ? ownName(node) ?? "Items" : nil)
        }
        func openPage() {
            let readingOrder = webAreas.isEmpty ? ordered : ordered.filter(inPage) + ordered.filter { !inPage($0) }
            self.readingOrder = readingOrder
            let appName = percept.app?.name ?? "App"
            let windowTitle = percept.windowTitleJSON.flatMap { display($0) }
            self.appName = appName
            self.windowTitle = windowTitle
            appendHeader()
            let ancestorsByPath = Dictionary(ordered.map { node in
                (node.path, (0..<node.path.count).reversed().compactMap { depth in
                    indexByPath[Array(node.path.prefix(depth))].map { ordered[$0] }
                })
            }, uniquingKeysWith: { first, _ in first })
            self.ancestorsByPath = ancestorsByPath
        }
        func ownCaptions() throws {
            var sharedScopes: Set<[Int]> = []
            for node in ordered where checkableRoles.contains(node.attributes.role) && controls[node.path] != nil {
                for scope in try ancestors(node.path) where ["AXGroup", "AXListItem", "AXParagraph"].contains(scope.attributes.role) {
                    let children = descendants(scope)
                    guard !sharedScopes.contains(scope.path) else { break }
                    if children.contains(where: { $0.path != node.path && checkableRoles.contains($0.attributes.role) }) {
                        sharedScopes.insert(scope.path)
                        break
                    }
                    let scopeRuns = try staticRuns(scope)
                    if let label = try controlLabel(node) {
                        let matches = scopeRuns.filter { same(ownName($0), label) }
                        if !matches.isEmpty {
                            captionPaths[node.path] = Set(matches.map(\.path))
                            break
                        }
                    }
                    guard
                          !children.contains(where: {
                              $0.path != node.path && labelOwners.contains($0.attributes.role)
                                  && !["AXGroup", "AXStaticText", "AXImage"].contains($0.attributes.role)
                          }),
                          !children.contains(where: { ["AXHeading", "AXWebArea"].contains($0.attributes.role) }),
                          children.filter({ $0.attributes.role == "AXParagraph" }).count <= 1 else { break }
                    let runs = scopeRuns.filter { !consumed.contains($0.path) }
                    guard let text = runText(runs) else { continue }
                    if try controlLabel(node) == nil { captions[node.path] = text }
                    if try same(text, controlLabel(node)) {
                        captionPaths[node.path] = Set(runs.map(\.path))
                        break
                    }
                }
            }
            let siblingsByParent = Dictionary(grouping: ordered) { Array($0.path.dropLast()) }
            for node in ordered where checkableRoles.contains(node.attributes.role) {
                guard let label = try controlLabel(node) else { continue }
                for sibling in siblingsByParent[Array(node.path.dropLast()), default: []]
                    where sibling.attributes.role == "AXStaticText" && same(ownName(sibling), label) {
                    captionPaths[node.path, default: []].insert(sibling.path)
                    captionPaths[node.path, default: []].formUnion(descendants(sibling).map(\.path))
                }
            }
            for paths in captionPaths.values { captionText.formUnion(paths) }
        }
        func classifyEditors() {
            for node in ordered where ["AXTextArea", "AXDocument"].contains(node.attributes.role) {
                let attributes = node.attributes
                if attributes.attributeGaps.contains(where: { gap in
                    gap.hasPrefix("AXValue:") || (gap.hasPrefix("AXSubrole:") && MacAXAttributeRead.textValueRoles.contains(attributes.role))
                }) {
                    editorReadings[node.path] = .unreadable
                    continue
                }
                let children = descendants(node)
                if children.contains(where: { ["AXHeading", "AXParagraph", "AXList", "AXListItem"].contains($0.attributes.role) }),
                   children.contains(where: { $0.attributes.role == "AXStaticText" && ownName($0) != nil }) {
                    let textNodes = children.filter { child in
                        ["AXStaticText", "AXHeading", "AXLink", "AXCheckBox"].contains(child.attributes.role)
                            && !descendants(child).contains(where: { $0.attributes.role == "AXStaticText" })
                            && (child.attributes.role != "AXHeading" || words[child.path]?.title != nil)
                    }
                    let parts = distinctTextNodes(textNodes).compactMap(ownName)
                    let value = words[node.path]?.value
                    let complete = value.map {
                        $0 != "⟨redacted⟩" && (same($0, parts.joined(separator: " ")) || same($0, parts.joined()))
                    } ?? true
                    if complete {
                        editorReadings[node.path] = .structured
                        controls.removeValue(forKey: node.path)
                    } else {
                        editorReadings[node.path] = .aggregate
                    }
                }
            }
        }
        func foldControls() throws {
            for node in ordered where controls[node.path] != nil {
                let a = node.attributes
                let actions = Set(a.actions).intersection(activationActions)
                if ["AXSeparator", "AXSplitter"].contains(a.role) {
                    controls.removeValue(forKey: node.path)
                    continue
                }
                if ["AXGroup", "AXMenu"].contains(a.role), ownName(node) == nil {
                    controls.removeValue(forKey: node.path)
                    continue
                }
                if ["AXGroup", "AXMenu", "AXStaticText", "AXImage"].contains(a.role), actions.isEmpty {
                    controls.removeValue(forKey: node.path)
                    continue
                }
                if a.role == "AXImage", try ancestors(node.path).contains(where: { owner in
                    guard owner.attributes.role == "AXGroup",
                          actions.isSubset(of: Set(owner.attributes.actions).intersection(activationActions)) else { return false }
                    let children = descendants(owner)
                    return children.filter({ $0.attributes.role == "AXHeading" }).count == 1
                        && children.filter({ checkableRoles.contains($0.attributes.role) }).count == 1
                }) {
                    controls.removeValue(forKey: node.path)
                    continue
                }
                guard ["AXGroup", "AXStaticText", "AXImage"].contains(a.role),
                      let owner = try ancestors(node.path).first(where: {
                          controls[$0.path] != nil && labelOwners.contains($0.attributes.role)
                      }), actions.isSubset(of: Set(owner.attributes.actions)),
                      try ownName(node) == nil || ownName(node).map({ name in
                          try controlLabel(owner).map { names($0, owner: name) } == true
                      }) == true || a.role == "AXImage"
                else { continue }
                controls.removeValue(forKey: node.path)
            }
            for node in ordered.reversed() where node.attributes.role == "AXGroup" && controls[node.path] != nil {
                let actions = descendants(node).filter {
                    controls[$0.path] != nil && (["AXButton", "AXLink"].contains($0.attributes.role) || checkableRoles.contains($0.attributes.role))
                }
                if try actions.contains(where: {
                    try (ownName(node) == nil || same(ownName(node), controlLabel($0)))
                        && Set(node.attributes.actions).intersection(activationActions).isSubset(of: Set($0.attributes.actions))
                }) { controls.removeValue(forKey: node.path) }
            }
            for group in ordered.reversed() where ["AXGroup", "AXListItem"].contains(group.attributes.role) {
                let children = descendants(group)
                let actions = children.filter { controls[$0.path] != nil && labelOwners.contains($0.attributes.role) }
                guard actions.count == 1, let owner = actions.first, labelOwners.contains(owner.attributes.role),
                      let label = try controlLabel(owner),
                      !children.contains(where: { ["AXHeading", "AXWebArea", "AXParagraph"].contains($0.attributes.role) }) else { continue }
                for child in children where ["AXStaticText", "AXGroup"].contains(child.attributes.role)
                    && same(ownName(child), label) {
                    if Set(child.attributes.actions).isSubset(of: Set(owner.attributes.actions)) {
                        controls.removeValue(forKey: child.path)
                    }
                    consumed.insert(child.path)
                }
            }
            for node in ordered where try controls[node.path] != nil && controlLabel(node) == nil && unnamedName(node) == nil {
                controls.removeValue(forKey: node.path)
            }
        }
        func findCompositeRows() throws {
            for group in ordered.reversed() where group.attributes.role == "AXGroup" {
                if controls[group.path] != nil { continue }
                let children = descendants(group)
                if children.contains(where: { compositeRows[$0.path] != nil }) { continue }
                let actions = try children.filter { child in
                    try controls[child.path] != nil && ["AXButton", "AXLink", "AXPopUpButton", "AXMenuButton"].contains(child.attributes.role)
                        && !ancestors(child.path).prefix(while: { $0.path != group.path }).contains {
                            controls[$0.path] != nil && labelOwners.contains($0.attributes.role)
                        }
                }
                let owners = try actions.filter { candidate in
                    guard ["AXButton", "AXLink"].contains(candidate.attributes.role),
                          let label = try controlLabel(candidate) else { return false }
                    var statuses = descendants(candidate).filter {
                        ["AXGroup", "AXImage"].contains($0.attributes.role) && controls[$0.path] == nil
                    }.compactMap(ownName)
                    if let value = display(controls[candidate.path]?.valueJSON) { statuses.append(value) }
                    var name = label
                    for status in statuses {
                        if let prefix = name.range(of: status + " ", options: [.anchored, .caseInsensitive]) {
                            name.removeSubrange(prefix)
                        }
                    }
                    let runName = try runText(staticRuns(candidate))
                    let identities = [name, runName].compactMap { $0 }.filter { !$0.isEmpty }
                    return try identities.contains { identity in
                        try actions.allSatisfy {
                            try $0.path == candidate.path || controlLabel($0).map { names($0, owner: identity) && !same($0, identity) } == true
                        }
                    }
                }
                guard actions.count > 1, owners.count == 1, let primary = owners.first,
                      children.filter({ controls[$0.path] != nil && $0.path != primary.path && $0.attributes.role != "AXImage" })
                          .allSatisfy({ actions.contains($0) }),
                      Set(try actions.compactMap(controlLabel)).count == actions.count,
                      actions.allSatisfy({ $0.attributes.actions.contains("AXPress") || $0.attributes.actions.contains("AXOpen") }),
                      try !children.contains(where: { child in
                          try child.attributes.role == "AXStaticText" && !ancestors(child.path).prefix(while: { $0.path != group.path })
                              .contains { controls[$0.path] != nil }
                      }) else { continue }
                compositeRows[group.path] = primary
                rowRelatedNames[primary.path] = try actions.filter { $0.path != primary.path }.compactMap(controlLabel)
                if let label = try controlLabel(primary), let visibleName = try runText(staticRuns(primary)),
                   !same(label, visibleName), let range = label.range(of: visibleName),
                   range.upperBound == label.endIndex,
                   try actions.filter({ $0.path != primary.path }).allSatisfy({
                       try controlLabel($0).map { names($0, owner: visibleName) } == true
                   }) {
                    let state = String(label[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !state.isEmpty {
                        rowIdentities[primary.path] = visibleName
                        namedStates[primary.path] = state
                    }
                }
                for image in children where image.attributes.role == "AXImage"
                    && Set(image.attributes.actions).intersection(activationActions).isSubset(of: Set(primary.attributes.actions)) {
                    controls.removeValue(forKey: image.path)
                }
            }
        }
        func nameControls() throws {
            for node in ordered where controls[node.path] != nil {
                if let label = try controlLabel(node) { controlNames[node.path] = label }
                else if let name = unnamedName(node) { controlNames[node.path] = name }
                else { controls.removeValue(forKey: node.path) }
            }
            for node in ordered where controls[node.path] != nil && labelOwners.contains(node.attributes.role) {
                guard let owner = try ancestors(node.path).first(where: {
                    controls[$0.path] != nil && labelOwners.contains($0.attributes.role)
                }), try same(controlLabel(node), controlLabel(owner)),
                      !Set(node.attributes.actions).intersection(activationActions).isEmpty,
                      Set(node.attributes.actions).isSubset(of: Set(owner.attributes.actions)),
                      descendants(node).allSatisfy({ ["AXGroup", "AXStaticText", "AXImage"].contains($0.attributes.role) }) else { continue }
                controls.removeValue(forKey: node.path)
            }
        }
        func titleDocuments() throws {
            let documentTitles = try Dictionary(webAreas.enumerated().map { ($0.element.path, try documentName($0.element, number: $0.offset + 1)) },
                uniquingKeysWith: { first, _ in first })
            self.documentTitles = documentTitles
            for editor in ordered where editor.attributes.role == "AXDocument" || editorReadings[editor.path] != nil {
                if let area = try ancestors(editor.path).first(where: { $0.attributes.role == "AXWebArea" }),
                   let title = documentTitles[area.path] {
                    captions[editor.path] = title
                    if controls[editor.path] != nil { controlNames[editor.path] = title }
                } else if let heading = try ancestors(editor.path).compactMap({ scope in
                    try descendants(scope).first(where: { $0.attributes.role == "AXHeading" }).flatMap(headingText)
                }).first {
                    captions[editor.path] = heading
                    if controls[editor.path] != nil { controlNames[editor.path] = heading }
                }
            }
        }
        func prepareSections() throws {
            let rowParents = Dictionary(grouping: compositeRows.keys) { Array($0.dropLast()) }
            let itemSections = Set(rowParents.filter { $0.value.count > 1 }.map(\.key))
            self.itemSections = itemSections
            for image in ordered where image.attributes.role == "AXImage" {
                for scope in try ancestors(image.path) where scope.attributes.role == "AXGroup" {
                    let children = descendants(scope)
                    let headings = children.filter { $0.attributes.role == "AXHeading" }
                    if headings.count > 1 { break }
                    guard let heading = headings.first, try headingText(heading) != nil,
                          children.contains(where: { checkableRoles.contains($0.attributes.role) }),
                          MacPerceptionCompiler.pathIsBefore(image.path, heading.path) else { continue }
                    cardHeadings[scope.path] = heading
                    break
                }
            }
        }
    }
}
