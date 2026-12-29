import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MacScreenPageCompiler+Rendering.swift` | Emit ordered rows and derive page text and blocks from the same surviving headings and content |

extension MacScreenPageCompiler.PageCompilation {
    struct Row {
        enum Kind { case content, section, unnamed, heading }
        let text: String
        let path: [Int]
        let kind: Kind
        var section: Bool { kind == .section || kind == .unnamed }
        var block: JSONValue {
            .object(["text": .string(text), "path": .array(path.map { .int(Int64($0)) })])
        }
    }

    private func append(_ text: String, at path: [Int], kind: Row.Kind = .content) {
        rows.append(Row(text: text, path: path, kind: kind))
    }

    func appendHeader() {
        append(appName + (windowTitle.map { " · " + $0 } ?? "") + (isFront ? " · FRONT" : " · not front")
            + "\n" + MacScreenPageCompiler.actLine(frameID: frameID), at: [])
        if let menuReading {
            if let unavailable = menuReading.unavailable {
                append("Menus unavailable: " + unavailable, at: [])
            } else {
                let titles = MacMenuBar.topLevelNames(menuReading.items)
                if !titles.isEmpty {
                    append("Menus: " + titles.joined(separator: " · ") + MacScreenPageCompiler.menuHint, at: [])
                }
                if menuReading.incomplete { append("Menu coverage is partial; capped or unreadable menu items were not read.", at: []) }
            }
        } else {
            append("Menus unavailable: no confirmed app owner.", at: [])
        }
        append(SenseScreenThings.accessibilityReadLine, at: [])
    }

    func renderReadingOrder() throws {
        for node in readingOrder {
            guard !node.path.isEmpty, !consumed.contains(node.path) else { continue }
            let a = node.attributes
            let own = words[node.path]
            if try renderStructure(node, a: a, own: own) { continue }
            let subtree = descendants(node)
            if try renderRows(node, a: a, subtree: subtree) { continue }
            try renderText(node, a: a, own: own, subtree: subtree)
        }
    }
    func renderStructure(_ node: MacAXNode, a: MacAXAttributes, own: (title: String?, value: String?)?) throws -> Bool {
        if a.liveRegion {
            if let text = own?.value ?? own?.title, readable(text) {
                let leaves = descendants(node).filter { child in
                    controls[child.path] == nil && ownName(child) != nil
                        && !descendants(child).contains { ownName($0) != nil }
                }.compactMap(ownName)
                if !leaves.contains(where: { same(text, $0) }),
                   !same(text, leaves.joined(separator: " ")), !same(text, leaves.joined()) {
                    append(text, at: node.path)
                }
            }
            return true
        }
        if let heading = cardHeadings[node.path], let text = try headingText(heading) {
            append("\n### " + text, at: node.path, kind: .heading)
            consumed.insert(heading.path)
            consumed.formUnion(try staticRuns(heading).map(\.path))
        }
        switch editorReadings[node.path] {
        case .structured?:
            return true
        case .unreadable?:
            if controls[node.path] != nil {
                append(try controlRow(node, includeValue: false), at: node.path)
            }
            return true
        case .aggregate?:
            try renderAggregateDocument(node, own: own)
            return true
        case nil:
            break
        }
        if !webAreas.isEmpty, !inPage(node), !shellStarted {
            append("\n## Window controls", at: [], kind: .section)
            shellStarted = true
        }
        if a.role == "AXWebArea", let title = documentTitles[node.path] {
            append("\n## " + title, at: node.path, kind: .section)
            return true
        }
        if let summary = a.listSummary { append(summary, at: node.path) }
        if let section = sectionName(node), controls[node.path] == nil {
            append("\n## " + section, at: node.path, kind: ownName(node) == nil ? .unnamed : .section)
            return true
        }
        if let primary = compositeRows[node.path] {
            let states = descendants(node).filter { $0.attributes.role == "AXImage" && controls[$0.path] == nil }
                .compactMap(ownName).map { $0.lowercased() }
            let related = descendants(node).filter { controls[$0.path] != nil && $0.path != primary.path }
            let row = try controlRow(primary, extraDetails: states, related: related)
            consumed.formUnion(descendants(node).map(\.path))
            append(row, at: node.path)
            return true
        }
        return false
    }
    func renderAggregateDocument(_ node: MacAXNode, own: (title: String?, value: String?)?) throws {
        if controls[node.path] != nil {
            append(try controlRow(node, includeValue: false), at: node.path)
        }
        let body = own?.value ?? ""
        var cursor = body.startIndex
        var searchCursor = cursor
        var inlineLinks: [(node: MacAXNode, range: Range<String.Index>)] = []
        var unplaced: [MacAXNode] = []
        func appendAggregate(until end: String.Index) throws {
            if inlineLinks.isEmpty {
                let text = String(body[cursor..<end]).trimmingCharacters(in: .newlines)
                if !text.isEmpty { append(text, at: node.path) }
            } else {
                var lineStart = cursor
                var renderedLines: [String] = []
                while lineStart < end {
                    var lineEnd = body.range(of: "\n", range: lineStart..<end)?.lowerBound ?? end
                    while let crossing = inlineLinks.first(where: {
                        $0.range.lowerBound < lineEnd && $0.range.upperBound > lineEnd
                    }) {
                        lineEnd = body.range(of: "\n", range: crossing.range.upperBound..<end)?.lowerBound ?? end
                    }
                    let links = inlineLinks.filter {
                        $0.range.lowerBound >= lineStart && $0.range.upperBound <= lineEnd
                    }
                    var text = ""
                    var position = lineStart
                    var handles: [String] = []
                    for link in links {
                        let last = body.index(before: link.range.upperBound)
                        if body[last] == "," {
                            text += body[position..<last] + " (link),"
                        } else {
                            text += body[position..<link.range.upperBound] + " (link)"
                        }
                        position = link.range.upperBound
                        handles.append(try controlRow(link.node, inlineName: ""))
                    }
                    text += body[position..<lineEnd]
                    if !handles.isEmpty { text += " " + handles.joined(separator: " · ") }
                    renderedLines.append(text)
                    lineStart = lineEnd < end ? body.index(after: lineEnd) : end
                }
                let text = renderedLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
                if !text.isEmpty { append(text, at: node.path) }
            }
            inlineLinks.removeAll()
            cursor = end
        }
        for child in descendants(node) where controls[child.path] != nil {
            guard let label = try controlLabel(child) else { unplaced.append(child); continue }
            let pattern = label.split(whereSeparator: \.isWhitespace)
                .map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s+")
            guard !pattern.isEmpty, let range = body.range(of: pattern, options: .regularExpression, range: searchCursor..<body.endIndex) else {
                unplaced.append(child)
                continue
            }
            searchCursor = range.upperBound
            if child.attributes.role == "AXLink" {
                inlineLinks.append((child, range))
                continue
            }
            try appendAggregate(until: range.lowerBound)
            append(try controlRow(child), at: child.path)
            cursor = range.upperBound
        }
        try appendAggregate(until: body.endIndex)
        for child in unplaced { append(try controlRow(child), at: child.path) }
        append("raw view · accessibility · The editor value was served once; its structured children do not expose the same complete text.",
            at: node.path)
        consumed.formUnion(descendants(node).map(\.path))
    }
    func renderRows(_ node: MacAXNode, a: MacAXAttributes, subtree: ArraySlice<MacAXNode>) throws -> Bool {
        if ["AXGroup", "AXParagraph", "AXStaticText"].contains(a.role), controls[node.path] == nil,
           !subtree.contains(where: { !["AXGroup", "AXStaticText", "AXLink"].contains($0.attributes.role) }),
           !subtree.contains(where: { controls[$0.path] != nil && !["AXLink", "AXStaticText"].contains($0.attributes.role) }) {
            let units = try subtree.filter { child in
                if child.attributes.role == "AXLink" { return controls[child.path] != nil }
                return try child.attributes.role == "AXStaticText" && ownName(child) != nil
                    && !descendants(child).contains(where: { $0.attributes.role == "AXStaticText" || $0.attributes.role == "AXLink" })
                    && !ancestors(child.path).prefix(while: { $0.path != node.path }).contains(where: { $0.attributes.role == "AXLink" })
            }
            let frames = units.compactMap { $0.attributes.frame }
            let oneLine = frames.count == units.count && frames.first.map { first in
                frames.allSatisfy { $0.w > 0 && $0.h > 0 && $0.y < first.y + first.h && $0.y + $0.h > first.y }
            } == true
            let hasRunBoundaries = units.indices.dropLast().allSatisfy { index in
                let left = words[units[index].path]?.value ?? words[units[index].path]?.title ?? ""
                let right = words[units[index + 1].path]?.value ?? words[units[index + 1].path]?.title ?? ""
                return left.last?.isWhitespace == true || right.first?.isWhitespace == true
            }
            if units.count > 1, units.contains(where: { $0.attributes.role == "AXLink" }),
               a.role == "AXParagraph" || oneLine || hasRunBoundaries {
                var parts: [String] = []
                var handles: [String] = []
                for unit in units {
                    if unit.attributes.role == "AXLink" {
                        let label = try controlLabel(unit)
                        let name = try identity(unit, states: rowStates(unit, label: label))
                        let comma = label?.hasSuffix(",") == true ? "," : ""
                        parts.append(name + " (link)" + comma)
                        handles.append(try controlRow(unit, inlineName: ""))
                    }
                    else if let text = ownName(unit), try !representedByControl(text, path: unit.path) { parts.append(text) }
                }
                append(parts.joined(separator: " ") + " " + handles.joined(separator: " · "), at: node.path)
                consumed.formUnion(subtree.map(\.path))
                return true
            }
        }
        if controls[node.path] != nil {
            consumed.formUnion(captionPaths[node.path] ?? [])
            let composite = labelOwners.contains(a.role)
            let children = try composite ? descendants(node).filter {
                try controls[$0.path] != nil && !ancestors($0.path).prefix(while: { $0.path != node.path })
                    .contains { $0.attributes.role == "AXWebArea" }
            } : []
            let states = composite ? descendants(node).filter {
                $0.attributes.role == "AXImage" && controls[$0.path] == nil
            }.compactMap(ownName).map { $0.lowercased() } : []
            var row = try controlRow(node, extraDetails: states)
            let ownerLabel = try controlLabel(node)
            var labels = Set<String>()
            if let ownerLabel { labels.insert(TextNormalization.collapseWhitespace(ownerLabel)) }
            for child in children {
                consumed.insert(child.path)
                let label = try controlLabel(child)
                if let label { labels.insert(TextNormalization.collapseWhitespace(label)) }
                let repeatsOwner = same(label, ownerLabel)
                let inlineName = repeatsOwner ? "" : nil
                row += " · " + (try controlRow(child, inlineName: inlineName))
            }
            let runPaths = Set(try staticRuns(node).map(\.path))
            for child in descendants(node) where try !ancestors(child.path).prefix(while: { $0.path != node.path })
                .contains(where: { $0.attributes.role == "AXWebArea" }) {
                if controls[child.path] == nil,
                   let text = words[child.path]?.value ?? words[child.path]?.title,
                   runPaths.contains(child.path) || child.attributes.role == "AXImage"
                    || labels.contains(TextNormalization.collapseWhitespace(text)) {
                    consumed.insert(child.path)
                }
            }
            append(row, at: node.path)
            return true
        }
        let runs = try staticRuns(node)
        let runFrames = runs.compactMap { $0.attributes.frame }
        let oneLine = runFrames.count == runs.count && runFrames.first.map { first in
            runFrames.allSatisfy { $0.w > 0 && $0.h > 0 && $0.y < first.y + first.h && $0.y + $0.h > first.y }
        } == true
        if ["AXGroup", "AXStaticText"].contains(a.role), runs.count > 1,
           (a.role == "AXStaticText" || oneLine),
           !descendants(node).contains(where: { controls[$0.path] != nil || ["AXHeading", "AXWebArea"].contains($0.attributes.role) }),
           let text = runText(runs) {
            append(text, at: node.path)
            consumed.formUnion(descendants(node).map(\.path))
            return true
        }
        if a.role == "AXHeading" {
            let descendants = try self.descendants(node).filter { child in
                try child.attributes.role == "AXStaticText"
                    && !ancestors(child.path).contains { controls[$0.path] != nil }
                    && !ancestors(child.path).prefix(while: { $0.path != node.path })
                        .contains { $0.attributes.role == "AXWebArea" }
            }
            let parts = descendants.compactMap { words[$0.path]?.value ?? words[$0.path]?.title }
            if let heading = try headingText(node) {
                let section = try ancestors(node.path).compactMap { ancestor in
                    sectionName(ancestor) ?? documentTitles[ancestor.path]
                }.first
                if !same(heading, section) { append("\n### " + heading, at: node.path, kind: .heading) }
                for child in descendants {
                    if let text = words[child.path]?.value ?? words[child.path]?.title,
                       same(text, heading) || same(parts.joined(separator: " "), heading) { consumed.insert(child.path) }
                }
                consumed.formUnion(try staticRuns(node).map(\.path))
            }
            return true
        }
        if a.role == "AXGroup", let name = ownName(node), try staticRuns(node).count <= 1,
           !descendants(node).contains(where: { controls[$0.path] != nil || !["AXGroup", "AXImage", "AXStaticText"].contains($0.attributes.role) }),
           descendants(node).compactMap(ownName).allSatisfy({ same($0, name) }) {
            let scope = try ancestors(node.path).first { $0.attributes.role == "AXWebArea" || sectionName($0) != nil }?.path ?? []
            let identity: String
            if let frame = node.attributes.frame, frame.w > 0, frame.h > 0 {
                identity = [frame.x, frame.y, frame.w, frame.h].map { String($0) }.joined(separator: ",")
            } else { identity = "path:" + node.path.map(String.init).joined(separator: ".") }
            let key = "\(scope):\(name):\(identity)"
            if statusGroups.insert(key).inserted { append(name, at: node.path) }
            consumed.formUnion(descendants(node).map(\.path))
            return true
        }
        return false
    }
    func renderText(_ node: MacAXNode, a: MacAXAttributes, own: (title: String?, value: String?)?, subtree: ArraySlice<MacAXNode>) throws {
        if a.role == "AXGroup", controls[node.path] == nil, own?.value == nil { return }
        guard !["AXListMarker", "AXSeparator", "AXSplitter"].contains(a.role),
              !a.liveRegion, let text = own?.value ?? own?.title, readable(text), text != a.role else { return }
        if captionText.contains(node.path) { return }
        if try same(text, windowTitle) || representedByControl(text, path: node.path) { return }
        let leaves = subtree.filter { child in
            guard (words[child.path]?.value ?? words[child.path]?.title) != nil else { return false }
            return !descendants(child).contains { (words[$0.path]?.value ?? words[$0.path]?.title) != nil }
        }
        let descendantWords = leaves.compactMap { words[$0.path]?.value ?? words[$0.path]?.title }
        if descendantWords.contains(where: { same(text, $0) }) { return }
        let aggregate = !descendantWords.isEmpty
            && (same(text, descendantWords.joined(separator: " ")) || same(text, descendantWords.joined()))
        if aggregate {
            if subtree.contains(where: { controls[$0.path] != nil || $0.attributes.role == "AXWebArea" }) { return }
            consumed.formUnion(subtree.map(\.path))
        }
        let listItem = try a.role == "AXListItem" || ancestors(node.path).contains { $0.attributes.role == "AXListItem" }
        append((listItem ? "- " : "") + text, at: node.path)
    }

    func finish() throws -> MacScreenPageCompiler.Compilation {
        if snapshot.truncated {
            append("raw view · accessibility · The source tree is incomplete: " + snapshot.truncationReasons.joined(separator: ", "), at: [])
        }
        var lastHeading: Row?
        let retained = rows.enumerated().compactMap { index, row -> Row? in
            guard row.kind != .content else { return row }
            if row.section {
                let next = rows[(index + 1)...].first { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                guard let next, !next.section else { return nil }
            }
            if let previous = lastHeading, previous.kind == .unnamed, row.kind == .unnamed,
               previous.text == row.text, row.path.count > previous.path.count, row.path.starts(with: previous.path) {
                return nil
            }
            lastHeading = row
            return row
        }
        return MacScreenPageCompiler.Compilation(page: NativePage(corner: corner,
            address: try JSONValue.object(["app": .string(bundle), "__sense_screen_frame": .string(frameID)]).serialize(pretty: false),
            title: appName, text: retained.map(\.text).joined(separator: "\n"), things: things),
            blocks: .array(retained.map(\.block)),
            unreadableEditorCount: editorReadings.values.count(where: { $0 == .unreadable }))
    }
}
