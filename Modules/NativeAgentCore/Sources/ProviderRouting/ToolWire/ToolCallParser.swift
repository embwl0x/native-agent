import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ToolCallParser.swift` | Provider text-wire framing, invocation parsing and protocol validation |

package enum ToolCallParser {
    private static let regionStartRegex = try! NSRegularExpression(
        pattern: #"(?im)^[ \t]*</?[\w:.-]*?(?:invoke|parameter|tool_|function_call)|<(?:function_calls>|tool_use\s|invoke\s+name=)"#)
    private static let resultMarkupRegex = try! NSRegularExpression(pattern: #"(?i)<function_results?|<tool_results?|NativeAgent tool result #"#)
    private static let namedOpeningRegex = try! NSRegularExpression(pattern: #"<(?:tool_use|invoke)\s+(?:id="[^"]*"\s+)?name="([^"]+)"\s*>"#)
    private static let closingOpeningRegex = try! NSRegularExpression(pattern: namedOpeningRegex.pattern + #"\s*\z"#)
    private static let writtenNameRegex = try! NSRegularExpression(pattern: #"[":]([\w.-]+)[">]"#)
    private static let looseParameterRegex = try! NSRegularExpression(pattern: #"<parameter[_ ]name\s*=\s*"([^"]+)"\s*>([^<{\x{FFFC}]*)<"#)
    private static let emptyInvokeRegex = try! NSRegularExpression(pattern: #"<invoke\s+name="([^"]+)"\s*>\s*</invoke>"#)
    private static let invokeOpeningRegex = try! NSRegularExpression(pattern: "(?i)<invoke")

    package static func writtenCalls(_ raw: String, resolves: (String) throws -> Bool) rethrows -> [ParsedToolCall]? {
        let unquoted = unquotedProtocolText(raw) as NSString
        let start = regionStartRegex.rangeOfFirstMatch(in: unquoted as String, range: NSRange(location: 0, length: unquoted.length))
        guard start.location != NSNotFound else { return nil }
        let region = (raw as NSString).substring(from: start.location) as NSString
        let whole = NSRange(location: 0, length: region.length)
        let rest = NSMutableString(string: region)
        func blank(_ range: NSRange) { rest.replaceCharacters(in: range, with: String(repeating: "\u{FFFC}", count: range.length)) }
        var calls: [(at: Int, call: ParsedToolCall)] = []
        var fields: [(at: Int, key: String, text: String?, object: [String: JSONValue]?)] = []
        for m in parameterRegex.matches(in: region as String, range: whole) {
            let key = region.substring(with: m.range(at: 1)), text = region.substring(with: m.range(at: 2))
            if let object = markerObject(text.trimmingCharacters(in: .whitespacesAndNewlines)), try resolves(key) {
                calls.append((m.range.location, ParsedToolCall(id: "", name: key, input: object)))
            } else { fields.append((m.range.location, key, text, nil)) }
            blank(m.range)
        }
        var cursor = 0
        while cursor < rest.length {
            let brace = rest.range(of: "{", range: NSRange(location: cursor, length: rest.length - cursor))
            guard brace.location != NSNotFound else { break }
            let before = rest.substring(to: brace.location)
            guard before.last(where: { !$0.isWhitespace }) == ">" else { cursor = brace.location + 1; continue }
            guard let object = writtenObject(rest.substring(from: brace.location)) else { return [] }
            let lead = (before as NSString).substring(from: cursor) as NSString
            let leadRange = NSRange(location: 0, length: lead.length)
            let names = writtenNameRegex.matches(in: lead as String, range: leadRange).map { lead.substring(with: $0.range(at: 1)) }
            let opening = closingOpeningRegex.firstMatch(in: lead as String, range: leadRange)
            if let last = names.last, ["args", "input", "arguments"].contains(last) {
                fields.append((brace.location, last, nil, object.value))
            } else if let opening {
                calls.append((brace.location, ParsedToolCall(id: "", name: lead.substring(with: opening.range(at: 1)), input: object.value)))
            } else if let name = try names.last(where: resolves) {
                calls.append((brace.location, ParsedToolCall(id: "", name: name, input: object.value)))
            } else if ["action", "actions", "page", "find"].contains(where: { object.value[$0] != nil }) {
                calls.append((brace.location, ParsedToolCall(id: "", name: "app", input: object.value)))
            }
            blank(NSRange(location: brace.location, length: object.length))
            cursor = brace.location + object.length
        }
        for m in looseParameterRegex.matches(in: rest as String, range: whole) {
            fields.append((m.range.location, rest.substring(with: m.range(at: 1)), rest.substring(with: m.range(at: 2)), nil))
        }
        for m in emptyInvokeRegex.matches(in: rest as String, range: whole) {
            calls.append((m.range.location, ParsedToolCall(id: "", name: rest.substring(with: m.range(at: 1)), input: [:])))
        }
        let end = resultMarkupRegex.rangeOfFirstMatch(in: rest as String, range: whole)
        let limit = end.location == NSNotFound ? rest.length : end.location
        let openings = invokeOpeningRegex.matches(in: rest as String, range: whole).map(\.range.location)
        for (index, from) in ([0] + openings).enumerated() {
            let to = index < openings.count ? openings[index] : rest.length
            let own = fields.filter { $0.at >= from && $0.at < to }.sorted { $0.at < $1.at }
            guard let first = own.first, to > from else { continue }
            var input: [String: JSONValue] = [:], rawText: [String: String] = [:], repeated: [String] = []
            for field in own {
                if input[field.key] != nil { repeated.append(field.key) }
                if let object = field.object { input[field.key] = .object(object); continue }
                let text = field.text ?? "", trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.first.map({ "{[0123456789-tfn".contains($0) }) == true, let parsed = try? JSONValue.parse(Data(trimmed.utf8)) {
                    input[field.key] = parsed
                    rawText[field.key] = text
                } else { input[field.key] = .string(text) }
            }
            let head = rest.substring(with: NSRange(location: from, length: first.at - from)) as NSString
            let headRange = NSRange(location: 0, length: head.length)
            var name = namedOpeningRegex.matches(in: head as String, range: headRange).last.map { head.substring(with: $0.range(at: 1)) }
            if name == nil {
                name = try writtenNameRegex.matches(in: head as String, range: headRange).map { head.substring(with: $0.range(at: 1)) }.last(where: resolves)
            }
            if name == nil, let named = (input["name"] ?? input["tool"])?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !named.isEmpty {
                name = named
                input["name"] = nil
                input["tool"] = nil
            }
            if input["action"] == nil {
                for key in ["input", "args", "arguments"] {
                    guard case .object(let object)? = input[key] else { continue }
                    input[key] = nil
                    rawText[key] = nil
                    input.merge(object) { $1 }
                }
            }
            guard let name = name ?? (input["action"] != nil ? "app" : nil) else { continue }
            var call = ParsedToolCall(id: "", name: name, input: input, invokeRawText: rawText)
            call.repeatedKeys = repeated
            calls.append((first.at, call))
        }
        return calls.filter { $0.at < limit }.sorted { $0.at < $1.at }.map(\.call)
    }

    private static func writtenObject(_ text: String) -> (length: Int, value: [String: JSONValue])? {
        let ns = text as NSString
        if case .closed(let end, _)? = JSONByteScanner.objectRead(text, closers: []), let object = markerObject(ns.substring(to: end)) {
            return (end, object)
        }
        return nil
    }

    private static let callTagEnd = #"(?=[\s/>=]|\z)"#
    private static let brokenCallHead = #"<tool_name[ \t]*="#
    private static let brokenCallRegex = try! NSRegularExpression(pattern: "(?i)" + brokenCallHead)

    package static func throughLastToolMarker(_ raw: String) -> String {
        guard ["</tool_use>", "</invoke>", "</function_calls>"].contains(where: raw.contains) else { return raw }
        var cut = raw
        if let open = cut.range(of: "<function_calls>", options: .backwards),
           cut.range(of: "</function_calls>", range: open.upperBound..<cut.endIndex) == nil {
            cut += "\n</function_calls>"
        }
        return cut
    }

    // The model's trained <invoke> tag around a JSON object is the same call, closed by either tag; any other <invoke> body is the <parameter> form.
    private static let invokeMarker = #"<invoke(?=[^>]*>\s*\{)\s+name="([^"]+)"\s*>([\s\S]*?)(</(?:tool_use|invoke)>)"#

    private static let toolUseMarkerRegexes = [
        #"<tool_use\s+id="[^"]*"\s+name="[^"]+"\s*>[\s\S]*?</tool_use>"#,
        #"<tool_use\s+name="[^"]+"\s*>[\s\S]*?</tool_use>"#,
        invokeMarker,
        #"</?function_calls>"#,
        #"<invoke\s+name="[^"]+"\s*>[\s\S]*?</invoke>"#,
        #"<(invoke[\w-]*)\s*>[\s\S]*?</\1>"#,
        #"(?:<parameter\s+name="[^"]+"\s*>[\s\S]*?</parameter>\s*)+(?:</invoke[\w-]*>)?"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    package static func stripToolUseMarkers(_ raw: String) -> String {
        var s = raw
        for rx in toolUseMarkerRegexes {
            let quoted = codeRanges(in: s)
            var spans: [NSRange] = []
            for match in rx.matches(in: s, range: NSRange(s.startIndex..., in: s))
                where !quoted.contains(where: { NSLocationInRange(match.range.location, $0) }) {
                guard match.range.location >= spans.last.map({ NSMaxRange($0) }) ?? 0 else { continue }
                // A call goes through its JSON's end, so a closing marker inside one of its strings goes with it.
                let end = max(NSMaxRange(match.range), callEnd(at: match.range.location, in: s) ?? 0)
                spans.append(NSRange(location: match.range.location, length: end - match.range.location))
            }
            let result = NSMutableString(string: s)
            for span in spans.reversed() {
                result.replaceCharacters(in: span, with: "")
            }
            s = result as String
        }
        return s
    }

    package static func executableCalls(_ calls: [ParsedToolCall]) -> [ParsedToolCall] {
        calls.filter { !isIgnorableToolName($0.name) }
    }

    package static func isIgnorableToolName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty
    }

    private static let placeholderPattern = #"_\w+_placeholder"#
    package static let callAttributeStarts = ["name=\"", "action=\"", "=\""]
    private static let callAttributeHead = #"(?:name|action)?=""#
    private static let callAttributePattern = #"(?im:^[ \t]*(?:"# + callAttributeHead + #"[^"\r\n]*"[ \t]+)*"#
        + callAttributeHead + #"[^"\r\n]*(?:"[ \t]*)?(?=\r?$))"#
    private static let protocolDebrisPattern = #"<parse_error>.*?(?:</parse_error>|\z)|<reasoning_effort>[^<]*(?:</reasoning_effort>|\z)|</?(?:parse|function_(?:calls|results?)|tool_results?|result)\b[^<>]*>|"#
        + placeholderPattern + "|" + callAttributePattern + #"|(?m:"# + brokenCallHead + #"[^<>\r\n]*(?:>|(?=\r?$)))"#
        + #"|(?m:^[ \t]*/(?:function_(?:calls|results?)|invoke|parameter|tool_use|tool_results?)>[ \t]*(?:\r?\n|$))"#
        + #"|(?m:^[ \t]*</?[A-Za-z][\w-]*:?>?[ \t]*(?:\r?\n|$))|(?m:^[ \t]*</?(?<snaketag>[A-Za-z]+[_-][\w-]*)(?:[ \t]*=[ \t]*"[^"\r\n]*"|[ \t]+[^<>\r\n]*)?>(?:[^<\r\n]*</\k<snaketag>>)?[ \t]*(?:\r?\n|$))"#

    package static func unfinishedCallAttribute(in raw: String, lineHasProse: Bool) -> Range<String.Index>? {
        let start = lineHasProse ? #"(?<=\n)"# : #"(?m:^)"#
        return raw.range(of: start + "[ \t]*" + callAttributeHead + #"[^\r\n]*\z"#, options: [.regularExpression, .caseInsensitive])
    }

    private static let codeRegionRegexes = [
        #"(?ms)^[ \t]*(`{3,})[^\r\n]*\r?\n(.*?)(?:^[ \t]*\1`*[ \t]*\r?$|\z)"#,
        #"(?ms)^[ \t]*(~{3,})[^\r\n]*\r?\n(.*?)(?:^[ \t]*\1~*[ \t]*\r?$|\z)"#,
        #"(?m)^[ \t]*>[^\r\n]*"#,
        #"(?s)["'“‘]\s*<(?:function_calls>|tool_use\b|invoke\b).*?</(?:function_calls|tool_use|invoke)>\s*["'”’]"#,
        #"(?s)(`+)(?!`)(.*?)(?<!`)\1(?!`)"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    private static func codeRanges(in raw: String) -> [NSRange] {
        codeRegionRegexes.flatMap { $0.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)).map(\.range) }
    }

    /// Keep offsets while hiding quoted examples from protocol detection.
    private static func unquotedProtocolText(_ raw: String) -> String {
        let text = NSMutableString(string: raw)
        for range in codeRanges(in: raw) {
            text.replaceCharacters(in: range, with: String(repeating: " ", count: range.length))
        }
        return text as String
    }

    private static let orphanRegex = try! NSRegularExpression(
        pattern: #"(?im)^[ \t]*(?:</?(?:tool_use|invoke|parameter)"# + callTagEnd + #"|_?(?:tool_use|ool_use)\b[ \t>])"#)
    private static let fabricatedResultRegex = try! NSRegularExpression(
        pattern: #"(?im)<function_results>|^[ \t]*(?:<tool_result|NativeAgent tool result #)"#)
    private static let invokeStartRegex = try! NSRegularExpression(pattern: #"(?im)^[ \t]*(?:<function_calls>\s*)?<invoke\b"#)
    private static let formattedMarkerRegex = try! NSRegularExpression(
        pattern: #"(?is)(?:\*\*|__)\s*<(?:tool_use|invoke)\b[\s\S]*?</(?:tool_use|invoke)>\s*(?:\*\*|__)"#)
    private static let headerRegex = try! NSRegularExpression(
        pattern: #"(?im)^[ \t]*(?:\d+[ \t]*)?(?:\*\*|__)?[ \t]*Tool[ \t]+Call[ \t]*(?::[ \t]*[A-Za-z0-9_.:-]*)?[ \t]*(?:\*\*|__)?[ \t]*$"#)
    private static let fencedJSONRegex = try! NSRegularExpression(pattern: #"(?is)(?:```|~~~)[ \t]*(?:json)?[ \t]*\r?\n[ \t]*\{[\s\S]*?(?:```|~~~)"#)
    private static let markerRegex = try! NSRegularExpression(
        pattern: #"<tool_use\s+(?:id="([^"]*)"\s+)?name="([^"]+)"\s*>([\s\S]*?)(</tool_use>)|"# + invokeMarker)
    private static let positionedMarkerRegex = try! NSRegularExpression(pattern: "(?=" + markerRegex.pattern + ")")
    private static let invokeRegex = try! NSRegularExpression(pattern: #"<invoke\s+name="([^"]+)"\s*>(?!\s*\{)([\s\S]*?)</invoke>"#)
    private static let namelessInvokeRegex = try! NSRegularExpression(pattern: #"<(invoke[\w-]*)\s*>([\s\S]*?)</\1>"#)
    private static let parameterRunRegex = try! NSRegularExpression(
        pattern: #"(?:<parameter\s+name="[^"]+"\s*>[\s\S]*?</parameter>\s*)+(?:</invoke[\w-]*>)?"#)
    private struct Marker {
        let name: String
        let body: String
        let bodyRange: NSRange
        let end: Int
    }

    /// A marker match's name, body and end, in whichever spelling it was written. The body is read as JSON: one JSON object runs to its own
    /// end and the closing marker written right after it, so a closing marker inside one of its strings is content. Any other body ends where
    /// the pattern ends it, at the first closing marker.
    private static func marker(_ m: NSTextCheckingResult, in ns: NSString) -> Marker {
        let g = m.range(at: 2).location != NSNotFound ? 2 : 5
        let name = ns.substring(with: m.range(at: g))
        let written = m.range(at: g + 1)
        let end = NSMaxRange(m.range(at: g + 2))
        let closers = g == 2 ? ["</tool_use>"] : ["</tool_use>", "</invoke>"]
        if case .closed(_, let closer?)? = JSONByteScanner.objectRead(ns.substring(from: written.location), closers: closers),
           written.location + closer.upperBound > end {
            let framed = NSRange(location: written.location, length: closer.lowerBound)
            let body = ns.substring(with: framed)
            if markerObject(body.trimmingCharacters(in: .whitespacesAndNewlines)) != nil {
                return Marker(name: name, body: body, bodyRange: framed, end: written.location + closer.upperBound)
            }
        }
        return Marker(name: name, body: ns.substring(with: written), bodyRange: written, end: end)
    }

    private static func callEnd(at location: Int, in text: String) -> Int? {
        let ns = text as NSString
        return markerRegex.firstMatch(in: text, options: .anchored, range: NSRange(location: location, length: ns.length - location))
            .map { marker($0, in: ns).end }
    }

    /// Each call marker in order, read through its JSON; a match that starts inside an earlier call is that call's text.
    private static func framedMarkers(in text: String) -> [(match: NSTextCheckingResult, call: Marker)] {
        let ns = text as NSString
        var found: [(match: NSTextCheckingResult, call: Marker)] = []
        for m in markerRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            where m.range.location >= (found.last?.call.end ?? 0) {
            found.append((m, marker(m, in: ns)))
        }
        return found
    }

    /// Offsets kept, each call's JSON arguments blanked: what their strings say is content, never Markdown around a marker.
    private static func blankingArguments(_ text: String) -> String {
        let result = NSMutableString(string: text)
        // Only arguments holding a "<" can hold marker text.
        for (_, call) in framedMarkers(in: text) where call.body.contains("<")
            && markerObject(call.body.trimmingCharacters(in: .whitespacesAndNewlines)) != nil {
            result.replaceCharacters(in: call.bodyRange, with: String(repeating: " ", count: call.bodyRange.length))
        }
        return result as String
    }
    private static let parameterRegex = try! NSRegularExpression(pattern: #"<parameter\s+name="([^"]+)"\s*>([\s\S]*?)</parameter>"#)

    /// Control debris is not prose, even when the provider ends inside it. Keep fenced and inline code and complete calls intact, including their
    /// arguments.
    package static func stripProtocolDebris(_ raw: String, lineHasProse: Bool = false) -> String {
        if lineHasProse { return String(stripProtocolDebris("x" + raw).dropFirst()) }
        let ns = raw as NSString
        let framed = framedMarkers(in: raw).filter { $0.call.end > NSMaxRange($0.match.range) }
        guard !framed.isEmpty else { return strippingDebris(raw) }
        // A call whose JSON runs past the first closing marker (one written inside a string) is kept whole; the pattern reads the rest.
        let quoted = codeRanges(in: raw)
        var kept = ""
        var from = 0
        for (m, call) in framed where !quoted.contains(where: { NSLocationInRange(m.range.location, $0) }) {
            kept += strippingDebris(ns.substring(with: NSRange(location: from, length: m.range.location - from)))
                + ns.substring(with: NSRange(location: m.range.location, length: call.end - m.range.location))
            from = call.end
        }
        return kept + strippingDebris(ns.substring(from: from))
    }

    private static let strippingDebrisRegex = try! NSRegularExpression(
        pattern: #"(?is)(```.*?```|~~~.*?~~~|(?<!`)(`+)(?!`).*?(?<!`)\2(?!`)|<tool_use\b[^<>]*>.*?</tool_use>"#
            + #"|<invoke\b[^<>]*>\s*\{.*?</(?:tool_use|invoke)>|<invoke\b[^<>]*>.*?</invoke>)|(?:"# + protocolDebrisPattern + ")")

    private static func strippingDebris(_ raw: String) -> String {
        // Expected protocol debris carries no receipt because a stamp cannot distinguish it from valid protocol.
        return strippingDebrisRegex.stringByReplacingMatches(
            in: raw, options: [], range: NSRange(raw.startIndex..., in: raw), withTemplate: "$1")
    }

    private static let textCallHead = try! NSRegularExpression(pattern:
        #"\A\s*(?:(?:`{3,}|~{3,})[\w+-]*[ \t]*\r?\n)?[\s`*~(\["']*(?:<[\w.-]+>\s*)*(?:<[\w.-]+\s+[^<>]*?\bname\s*=\s*["']|<)?([\w.-]+)["']?\s*[,(:>]?\s*\z"#)
    private static let textCallTail = try! NSRegularExpression(pattern: #"\A(?:[\s`*~)\]]|</[\w.-]+>)*\z"#)

    private static func textCallName(in text: String) -> String? {
        guard let open = text.firstIndex(of: "{") else { return nil }
        let head = String(text[..<open])
        guard let match = textCallHead.firstMatch(in: head, range: NSRange(head.startIndex..., in: head)),
              case .closed(let end, _)? = JSONByteScanner.objectRead(text[open...], closers: []),
              regexMatches(textCallTail, in: (String(text[open...]) as NSString).substring(from: end)) else { return nil }
        return (head as NSString).substring(with: match.range(at: 1))
    }

    package static func formattedToolCallViolation(
        in raw: String, toolNames: Set<String> = [], parseInvoke: Bool = false,
        resolvesMarker: (String) throws -> Bool = { _ in false },
        resolvesTextCall: (String) throws -> Bool
    ) rethrows -> ToolCallProtocolViolation? {
        if let name = textCallName(in: raw), try resolvesTextCall(name) {
            return ToolCallProtocolViolation(kind: .textOnlyCall)
        }
        let unquoted = unquotedProtocolText(raw)
        // Remove complete calls before looking for orphan tags or placeholders. Their arguments may legitimately contain these strings.
        let argumentsBlanked = blankingArguments(unquoted)
        let remainder = stripToolUseMarkers(argumentsBlanked)
        let stray: String? = if regexMatches(orphanRegex, in: remainder) || regexMatches(brokenCallRegex, in: remainder) {
            "a stray call tag or placeholder outside a complete call"
        }
            else if parseInvoke && regexMatches(fabricatedResultRegex, in: remainder) { "model-written result markup outside a call" }
            else if !unquoted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && stripProtocolDebris(unquoted).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { "call markup with no words or call around it" }
            else if !parseInvoke && regexMatches(invokeStartRegex, in: unquoted) { "invoke markup, which this conversation does not run" }
            else { nil }
        if let stray { return ToolCallProtocolViolation(kind: .malformedToolUseMarker, marker: stray) }

        if regexMatches(formattedMarkerRegex, in: argumentsBlanked) {
            return ToolCallProtocolViolation(kind: .formattedToolUseMarker)
        }

        // Require an exact call header followed by a fenced JSON object to avoid bouncing ordinary discussion of calls.
        if regexMatches(headerRegex, in: unquoted), regexMatches(fencedJSONRegex, in: raw) {
            return ToolCallProtocolViolation(kind: .markdownToolCallBlock)
        }

        let ns = raw as NSString
        let quoted = codeRanges(in: raw)
        for m in invokeRegex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            where !quoted.contains(where: { NSLocationInRange(m.range.location, $0) }) {
            if invokeParameters(in: ns.substring(with: m.range(at: 2))) == nil {
                return ToolCallProtocolViolation(kind: .malformedToolUseMarker, marker: "an invoke block whose parameters do not parse")
            }
        }
        for (m, call) in framedMarkers(in: raw) where !quoted.contains(where: { NSLocationInRange(m.range.location, $0) }) {
            // Only the text protocol runs invoke markup; on any other wire it is a call that will not run.
            if !parseInvoke, m.range(at: 5).location != NSNotFound {
                return ToolCallProtocolViolation(kind: .malformedToolUseMarker, marker: "invoke markup, which this conversation does not run")
            }
            if markerObject(call.body.trimmingCharacters(in: .whitespacesAndNewlines)) != nil { continue }
            guard try toolNames.contains(call.name) || resolvesMarker(call.name) else { continue }
            return ToolCallProtocolViolation(kind: .malformedToolUseMarker, marker: "a call marker whose body is not a JSON object")
        }
        return nil
    }

    package static let protocolMarkerStarts = [
        "<tool", "tool_use", "ool_use",
        "**tool call", "__tool call", "tool call:",
        "<function_calls", "</function_calls", "<invoke", "<parameter", "</tool_use", "</invoke", "</parameter",
        "_tool_use", "_fn_placeholder", "_call_placeholder", "<reasoning_effort", "<parse", "</parse",
        "<function_result", "</function_result", "</tool_result", "<result", "</result",
    ]

    private static let openMarkerRegex = try! NSRegularExpression(pattern: #"<(?:tool_use|invoke)\b[^>]*\bname="([^"]+)"[^>]*>"#)

    package static func callBeingWritten(in held: String) -> (name: String, input: Substring)? {
        let ns = held as NSString
        guard let open = openMarkerRegex.matches(in: held, range: NSRange(location: 0, length: ns.length)).last,
              let name = Range(open.range(at: 1), in: held), let body = Range(open.range, in: held) else { return nil }
        let input = held[body.upperBound...]
        // The input is read as JSON: while its object is still open, a closing marker inside one of its strings is content.
        if JSONByteScanner.objectRead(input, closers: []) == .open { return (String(held[name]), input) }
        guard !input.contains("</tool_use>"), !input.contains("</invoke>") else { return nil }
        return (String(held[name]), input)
    }

    /// Where a text-wire reply ends, read by the app as it arrives; nil while it has not ended. A `<function_calls>` block ends with its
    /// closing mark. A call that opens its own line with no
    /// block around it is a block of one and ends the reply where it ends: no closing mark is coming for it, and a model that is never
    /// stopped writes it again until the output runs out. Every call is read through its JSON, so a mark inside one of its strings is
    /// content, and so is a mark in prose that no block opened. `appended` is how many characters just arrived: a reply can only have
    /// ended inside them, so text read before is not read again. The end is a UTF-16 offset, as marker text is measured.
    package static func replyEnd(in text: String, appended: Int) -> Int? {
        let tail = text.suffix(appended + 20)
        guard ["</tool_use>", "</invoke>", "</function_calls>"].contains(where: tail.contains) else { return nil }
        let ns = text as NSString
        let unquoted = unquotedProtocolText(text) as NSString
        var cursor = 0
        var inBlock = false
        func blockClose(upTo limit: Int) -> Int? {
            let opener = unquoted.range(of: "<function_calls>", range: NSRange(location: cursor, length: limit - cursor))
            if opener.location != NSNotFound { inBlock = true }
            guard inBlock else { return nil }
            let from = opener.location == NSNotFound ? cursor : NSMaxRange(opener)
            let closer = unquoted.range(of: "</function_calls>", range: NSRange(location: from, length: limit - from))
            return closer.location == NSNotFound ? nil : NSMaxRange(closer)
        }
        for call in callSpans(text) where call.lowerBound >= cursor {
            if let close = blockClose(upTo: call.lowerBound) { return close }
            // A call still being written owns what follows its opening: a closing marker read so far is inside one of its strings.
            guard let end = writtenEnd(of: call, in: ns) else { return nil }
            if !inBlock {
                // A call opens its own line. One written after other words on a line may be an example whose closing backtick has not arrived.
                let line = ns.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: call.lowerBound))
                let lineStart = line.location == NSNotFound ? 0 : NSMaxRange(line)
                if ns.substring(with: NSRange(location: lineStart, length: call.lowerBound - lineStart)).allSatisfy(\.isWhitespace) { return end }
            }
            cursor = end
        }
        guard cursor <= ns.length else { return nil }
        let writing = openMarkerRegex.firstMatch(in: unquoted as String, range: NSRange(location: cursor, length: ns.length - cursor))
        return blockClose(upTo: writing?.range.location ?? ns.length)
    }

    private static func writtenEnd(of framed: Range<Int>, in ns: NSString) -> Int? {
        let opened = ns.range(of: ">", range: NSRange(location: framed.lowerBound, length: framed.count))
        guard opened.location != NSNotFound else { return nil }
        let closers = ns.substring(from: framed.lowerBound).hasPrefix("<tool_use") ? ["</tool_use>"] : ["</tool_use>", "</invoke>"]
        switch JSONByteScanner.objectRead(ns.substring(from: NSMaxRange(opened)), closers: closers) {
        case .open?, .closed(_, nil)?: return nil
        case .closed(_, let closer?)?: return NSMaxRange(opened) + closer.upperBound
        case nil: return framed.upperBound
        }
    }

    package static func opensAtProtocolMarker(_ held: String) -> Bool {
        if held.first == "_",
           String(held.prefix(while: { !$0.isWhitespace })).range(of: #"\A"# + placeholderPattern, options: .regularExpression) != nil {
            return true
        }
        return protocolMarkerStarts.contains { protocolMarkerRange($0, in: held, options: [.caseInsensitive, .anchored]) != nil }
    }

    private static func protocolMarkerRange(
        _ marker: String, in raw: String, options: String.CompareOptions = .caseInsensitive
    ) -> Range<String.Index>? {
        if ["<parameter", "</parameter", "<invoke", "<function_calls"].contains(marker) {
            let start = options.contains(.anchored) ? #"\A"# : ""
            return raw.range(of: start + marker + callTagEnd, options: [.caseInsensitive, .regularExpression])
        }
        return raw.range(of: marker, options: options)
    }

    /// Hold potential call text until the complete round can distinguish calls from examples.
    package static func earliestPotentialProtocolMarker(in raw: String) -> Range<String.Index>? {
        var candidates = protocolMarkerStarts.compactMap { protocolMarkerRange($0, in: raw) }
        if let placeholder = raw.range(of: placeholderPattern, options: .regularExpression) {
            candidates.append(placeholder)
        }
        if let tagLine = raw.range(of: #"(?m)^[ \t]*</?(?:[A-Za-z]*|[A-Za-z]+[_-][^\r\n]*)\z"#, options: .regularExpression) {
            candidates.append(tagLine)
        }
        if let region = raw.range(of: regionStartRegex.pattern, options: .regularExpression) { candidates.append(region) }
        if let tool = raw.range(of: "<tool", options: [.caseInsensitive]) {
            let prefix = raw[..<tool.lowerBound]
            // Keep a surrounding Markdown wrapper until the round can distinguish an example.
            for wrapper in ["```", "~~~", "**", "__", "`"] {
                if let start = prefix.range(of: wrapper, options: .backwards) {
                    candidates.append(start)
                }
            }
        }
        return candidates.min { $0.lowerBound < $1.lowerBound }
    }

    package static func visiblePrefix(in raw: String, lineHasProse: Bool = false) -> String {
        let unquoted = unquotedProtocolText(raw)
        if let candidate = earliestPotentialProtocolMarker(in: unquoted),
           let marker = Range(NSRange(candidate, in: unquoted), in: raw) {
            return stripProtocolDebris(String(raw[..<marker.lowerBound]), lineHasProse: lineHasProse)
        }
        return stripProtocolDebris(raw, lineHasProse: lineHasProse)
    }

    private static func regexMatches(_ regex: NSRegularExpression, in raw: String) -> Bool {
        let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        return regex.firstMatch(in: raw, range: range) != nil
    }

    static func markerObject(_ body: String) -> [String: JSONValue]? {
        guard case .object(let object)? = try? JSONValue.parse(Data(body.utf8)) else { return nil }
        return object
    }

    /// Validate the entire invoke body before constructing an argument map. Empty/whitespace bodies are the valid zero-argument call.
    private static func invokeParameters(in body: String) -> [NSTextCheckingResult]? {
        let ns = body as NSString
        let range = NSRange(location: 0, length: ns.length)
        let parameters = parameterRegex.matches(in: body, range: range)
        let keys = parameters.map { ns.substring(with: $0.range(at: 1)) }
        guard Set(keys).count == keys.count,
              parameterRegex.stringByReplacingMatches(in: body, range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return parameters
    }

    private static func callSpans(_ raw: String) -> [Range<Int>] {
        let ns = raw as NSString
        let whole = NSRange(location: 0, length: ns.length)
        let quoted = codeRanges(in: raw)
        func written(_ m: NSTextCheckingResult) -> Bool { !quoted.contains { NSLocationInRange(m.range.location, $0) } }
        func field(_ keys: [String], in body: String) -> String? {
            let b = body as NSString
            let found = parameterRegex.matches(in: body, range: NSRange(location: 0, length: b.length))
            return keys.lazy.compactMap { key in found.last { b.substring(with: $0.range(at: 1)) == key } }.first
                .map { b.substring(with: $0.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        var ends: [Int: Int] = [:]
        var consumed: [Bool: Int] = [:]
        for m in positionedMarkerRegex.matches(in: raw, range: whole) {
            let hasID = m.range(at: 1).location != NSNotFound
            guard m.range.location >= consumed[hasID, default: 0] else { continue }
            let call = marker(m, in: ns)
            consumed[hasID] = call.end
            guard written(m) else { continue }
            // An unclosed ID-less marker cannot swallow a later call; one JSON object swallowed none, whatever its strings say.
            if !hasID, call.body.contains("<tool_use"), markerObject(call.body.trimmingCharacters(in: .whitespacesAndNewlines)) == nil { continue }
            ends[m.range.location] = call.end
        }
        for m in invokeRegex.matches(in: raw, range: whole) where written(m) && invokeParameters(in: ns.substring(with: m.range(at: 2))) != nil {
            ends[m.range.location] = NSMaxRange(m.range)
        }
        for m in namelessInvokeRegex.matches(in: raw, range: whole) where written(m) {
            let body = ns.substring(with: m.range(at: 2))
            guard invokeParameters(in: body) != nil, field(["name", "tool"], in: body)?.isEmpty == false else { continue }
            ends[m.range.location] = NSMaxRange(m.range)
        }
        for m in parameterRunRegex.matches(in: raw, range: whole)
            where written(m) && field(["action"], in: ns.substring(with: m.range))?.isEmpty == false {
            ends[m.range.location] = NSMaxRange(m.range)
        }
        // A call written inside another call's body is that call's text, never a second call.
        var owned = 0
        return ends.keys.sorted().compactMap { start in
            guard start >= owned else { return nil }
            owned = ends[start]!
            return start..<owned
        }
    }
}
