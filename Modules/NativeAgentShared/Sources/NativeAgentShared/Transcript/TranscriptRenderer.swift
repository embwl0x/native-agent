import CoreGraphics
import Foundation
#if canImport(AppKit)
import AppKit
import SwiftUI
#else
import UIKit
#endif

// Blueprint: | `TranscriptRenderer.swift` | `TranscriptRenderer`, `TranscriptLook`, `TranscriptOwnLink` (a fold's, and the line of what the user held over a message): a block as styled paragraphs on the press, shared header and provenance heights, and each platform's look, the Mac's whole look here so the body's press and the window draw a paragraph alike, its inks travelling and kept by name (`name`) and drawn as the window's own (`ink`) |

public struct TranscriptLook {
    public static let provenanceHeight: CGFloat = 16
    public static let codeHeaderHeight: CGFloat = 22

    #if canImport(AppKit)
    public enum Mac {
        public static let captionSize: CGFloat = 11
        public static let labelSize: CGFloat = 13
        public static let bodySize: CGFloat = 16
        public static let titleSize: CGFloat = 20
        public static let roomGutter: CGFloat = 16
        public static let replyLeading: CGFloat = 1.5
        public static let replyLineSpacing: CGFloat = TranscriptLook.lineSpacing(font(bodySize, scale: 1), leading: replyLeading)
        public static let userBubbleMaxWidth: CGFloat = 512
        public static let messageGap: CGFloat = 16

        public static let text = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark]) == .vibrantDark ? .white : .labelColor
        }

        public static let secondary = NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark]) {
            case .vibrantDark?: NSColor.white.withAlphaComponent(GlassLook.secondaryInk)
            case .vibrantLight?: NSColor.black.withAlphaComponent(0.85)
            case .aqua?: NSColor.black.withAlphaComponent(0.6)
            default: .secondaryLabelColor
            }
        }

        public static let troubleInk = NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark]) {
            case .vibrantDark?: NSColor(srgbRed: 1, green: 0xF0 / 255, blue: 0xD8 / 255, alpha: 1)
            case .darkAqua?: NSColor(srgbRed: 1, green: 0x9F / 255, blue: 0x0A / 255, alpha: 1)
            default: NSColor(srgbRed: 0x86 / 255, green: 0x48 / 255, blue: 0, alpha: 1)
            }
        }

        private static let inked: [(drawn: NSAttributedString.Key, named: NSAttributedString.Key)] = [
            (.foregroundColor, TranscriptKey.ink), (.underlineColor, TranscriptKey.underlineInk),
        ]

        static func name(_ paragraph: NSMutableAttributedString) {
            let whole = NSRange(location: 0, length: paragraph.length)
            for key in inked {
                unsafe paragraph.enumerateAttribute(key.drawn, in: whole) { value, range, _ in
                    guard let role = value as? NSColor, role.type == .catalog else { return }
                    paragraph.removeAttribute(key.drawn, range: range)
                    paragraph.addAttribute(key.named, value: role.colorNameComponent, range: range)
                }
            }
        }

        static func ink(_ paragraph: NSMutableAttributedString) {
            let whole = NSRange(location: 0, length: paragraph.length)
            for key in inked {
                unsafe paragraph.enumerateAttribute(key.named, in: whole) { value, range, _ in
                    guard let role = value as? String else { return }
                    let ink: NSColor = switch role {
                    case NSColor.secondaryLabelColor.colorNameComponent: secondary
                    case NSColor.systemOrange.colorNameComponent: troubleInk
                    case NSColor.systemTeal.colorNameComponent: NSColor(NativeAgentMaterial.needsYou)
                    default: text
                    }
                    paragraph.addAttribute(key.drawn, value: ink, range: range)
                }
                paragraph.removeAttribute(key.named, range: whole)
            }
        }

        public static func font(_ size: CGFloat, scale: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
            .systemFont(ofSize: (size * scale).rounded(), weight: weight)
        }

        public static func scaledFont(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
            Font.system(.body, weight: weight).scaled(by: size / labelSize)
        }
    }
    #endif

    public static func lineSpacing(_ font: TranscriptFont, leading: CGFloat) -> CGFloat {
        max(0, (font.pointSize * leading - (font.ascender - font.descender + font.leading)).rounded())
    }

    public var gutter: CGFloat
    public var userSeatRoom: CGFloat
    public var userTextMax: CGFloat
    public var bubblePadH: CGFloat
    public var replyLineSpacing: CGFloat
    public var headingLineSpacing: CGFloat
    public var headingGap: CGFloat
    public var userLineSpacing: CGFloat
    public var quietLineSpacing: (_ role: String) -> CGFloat
    public var listMarkerColumn: CGFloat
    public var listMarkerGap: CGFloat
    public var listIndent: (_ depth: Int) -> CGFloat
    public var quoteIndent: CGFloat
    public var foldIndent: CGFloat
    public var codePad: CGFloat
    public var messageGap: CGFloat

    public var body: TranscriptFont
    public var quiet: TranscriptFont
    public var heading: TranscriptFont
    public var code: TranscriptFont
    public var caption: TranscriptFont
    public var foldHeadline: TranscriptFont
    public var codeLabel: TranscriptFont?

    public var label: TranscriptColor
    public var secondary: TranscriptColor
    public var listMarker: TranscriptColor
    public var trouble: () -> TranscriptColor

    public var styleLink: (_ link: URL, _ base: TranscriptFont, _ attributes: inout [NSAttributedString.Key: Any]) throws -> Void
    public var foldLink: (_ group: String) throws -> Any
    public var handLink: (_ messageID: String) throws -> Any
    public var placeLink: (_ place: String) throws -> Any
    public var openLink: (_ id: String) throws -> Any = { TranscriptOwnLink.open.url($0) }
    public var takeBackLink: (_ messageID: String) throws -> Any = { TranscriptOwnLink.takeBack.url($0) }
    public var waiting: TranscriptColor

    public init(gutter: CGFloat, userSeatRoom: CGFloat, userTextMax: CGFloat, bubblePadH: CGFloat, replyLineSpacing: CGFloat,
                userLineSpacing: CGFloat, quietLineSpacing: @escaping (_ role: String) -> CGFloat, listMarkerColumn: CGFloat,
                listMarkerGap: CGFloat, listIndent: @escaping (_ depth: Int) -> CGFloat, quoteIndent: CGFloat, foldIndent: CGFloat,
                codePad: CGFloat, messageGap: CGFloat, body: TranscriptFont, quiet: TranscriptFont, heading: TranscriptFont,
                code: TranscriptFont, caption: TranscriptFont, foldHeadline: TranscriptFont, codeLabel: TranscriptFont?,
                label: TranscriptColor, secondary: TranscriptColor, listMarker: TranscriptColor, trouble: @escaping () -> TranscriptColor,
                styleLink: @escaping (_ link: URL, _ base: TranscriptFont, _ attributes: inout [NSAttributedString.Key: Any]) throws -> Void,
                foldLink: @escaping (_ group: String) throws -> Any, handLink: @escaping (_ messageID: String) throws -> Any,
                placeLink: @escaping (_ place: String) throws -> Any, waiting: TranscriptColor,
                headingLineSpacing: CGFloat? = nil, headingGap: CGFloat = NativeAgentSpacing.xl) {
        self.gutter = gutter
        self.userSeatRoom = userSeatRoom
        self.userTextMax = userTextMax
        self.bubblePadH = bubblePadH
        self.replyLineSpacing = replyLineSpacing
        self.headingLineSpacing = headingLineSpacing ?? replyLineSpacing
        self.headingGap = headingGap
        self.userLineSpacing = userLineSpacing
        self.quietLineSpacing = quietLineSpacing
        self.listMarkerColumn = listMarkerColumn
        self.listMarkerGap = listMarkerGap
        self.listIndent = listIndent
        self.quoteIndent = quoteIndent
        self.foldIndent = foldIndent
        self.codePad = codePad
        self.messageGap = messageGap
        self.body = body
        self.quiet = quiet
        self.heading = heading
        self.code = code
        self.caption = caption
        self.foldHeadline = foldHeadline
        self.codeLabel = codeLabel
        self.label = label
        self.secondary = secondary
        self.listMarker = listMarker
        self.trouble = trouble
        self.styleLink = styleLink
        self.foldLink = foldLink
        self.handLink = handLink
        self.placeLink = placeLink
        self.waiting = waiting
    }
}

public struct TranscriptRenderer {
    public let width: CGFloat
    public let look: TranscriptLook

    public init(width: CGFloat, look: TranscriptLook) {
        self.width = width
        self.look = look
    }

    public func prepared(_ block: TranscriptBlock, relativeTo day: Date = Date()) throws -> TranscriptRenderedParagraph {
        let paragraph = try render(block, relativeTo: day)
#if canImport(AppKit)
        TranscriptLook.Mac.name(paragraph.body)
#endif
        return try TranscriptRenderedParagraph(block: block,
            body: AttributedString(paragraph.body, including: TranscriptAttributes.self),
            separator: AttributedString(paragraph.separator, including: TranscriptAttributes.self),
            mapping: .mapped([]))
    }

    public func render(_ block: TranscriptBlock, relativeTo day: Date = Date()) throws
        -> (body: NSMutableAttributedString, separator: NSAttributedString) {
        let body: NSMutableAttributedString
        switch block.kind {
        case .user(let runs, _, _):
            body = try inline(runs, font: look.body, color: look.label)
        case .reply(let runs, let ink):
            body = try (ink == .quiet ? inline(runs, font: look.quiet, color: look.secondary) : inline(runs, font: look.body, color: look.label))
        case .heading(let runs):
            body = try inline(runs, font: look.heading, color: look.label)
        case .quote(let runs):
            body = try inline(runs, font: look.body, color: look.secondary)
        case .listItem(let marker, _, let runs):
            body = NSMutableAttributedString(string: "\t" + marker + "\t", attributes: [.font: look.body, .foregroundColor: look.listMarker])
            body.append(try inline(runs, font: look.body, color: look.label))
        case .code(_, let text):
            body = NSMutableAttributedString(string: TranscriptRevealMapping.oneParagraph(text),
                                             attributes: [.font: look.code, .foregroundColor: look.label, .writingDirection: Self.logicalOrder])
        case .foldHeadline(let text, let failed):
            body = NSMutableAttributedString(string: TranscriptRevealMapping.oneParagraph(text), attributes: [
                .font: look.foldHeadline, .foregroundColor: failed ? look.trouble() : look.secondary,
            ])
            link(body, to: look.foldLink, block.messageID)
        case .hand(let held):
            body = NSMutableAttributedString(string: TranscriptRevealMapping.oneParagraph(held.shown), attributes: [
                .font: look.quiet, .foregroundColor: look.secondary,
            ])
            link(body, to: look.handLink, block.messageID)
        case .foldDetail(let text, let failed):
            body = NSMutableAttributedString(string: TranscriptRevealMapping.oneParagraph(text), attributes: [
                .font: look.quiet, .foregroundColor: failed ? look.trouble() : look.secondary,
            ])
        case .change(let change):
            let ink = change.left == true ? look.trouble() : look.secondary
            body = NSMutableAttributedString(string: TranscriptRevealMapping.oneParagraph(change.title), attributes: [
                .font: look.foldHeadline, .foregroundColor: change.left == true ? ink : look.label,
            ])
            if let place = change.link { link(body, to: look.placeLink, place) }
            if !change.said.isEmpty {
                body.append(NSAttributedString(string: TranscriptRevealMapping.oneParagraph(" · " + change.said),
                                               attributes: [.font: look.quiet, .foregroundColor: ink]))
            }
            if change.takesBack == true {
                body.append(NSAttributedString(string: " · ", attributes: [.font: look.quiet, .foregroundColor: ink]))
                let back = NSMutableAttributedString(string: TranscriptRevealMapping.oneParagraph(change.undoLabel), attributes: [.font: look.foldHeadline, .foregroundColor: look.label])
                link(back, to: look.takeBackLink, block.messageID)
                body.append(back)
            }
        case .gap(let date):
            body = NSMutableAttributedString(string: Self.gapLabel(date, relativeTo: day), attributes: [
                .font: look.caption, .foregroundColor: look.secondary,
            ])
        case .attachment:
            body = NSMutableAttributedString(string: "\u{FFFC}", attributes: [.font: look.body])
        }
        if body.length == 0 {
            var placeholder: [NSAttributedString.Key: Any] = [.font: baseFont(block)]
            if case .foldHeadline(_, let failed) = block.kind {
                placeholder = [.font: look.foldHeadline, .foregroundColor: failed ? look.trouble() : look.secondary]
            }
            body.append(NSAttributedString(string: " ", attributes: placeholder))
        }
        var attributes = try paragraphAttributes(block, body: body)
        body.addAttributes(attributes, range: NSRange(location: 0, length: body.length))
        direct(body, block: block, attributes: &attributes)
        return (body, separator(block, attributes))
    }

    private func link(_ body: NSMutableAttributedString, to link: (String) throws -> Any, _ id: String) {
        do {
            body.addAttribute(.link, value: try link(id), range: NSRange(location: 0, length: body.length))
        } catch {
            body.append(NSAttributedString(string: " · Action unavailable: \(error.localizedDescription)",
                                           attributes: [.font: look.quiet, .foregroundColor: look.trouble()]))
        }
    }

    private func separator(_ block: TranscriptBlock, _ paragraph: [NSAttributedString.Key: Any]) -> NSAttributedString {
        var attributes = paragraph
        attributes[.font] = baseFont(block)
        return NSAttributedString(string: "\n", attributes: attributes)
    }

    private func baseFont(_ block: TranscriptBlock) -> TranscriptFont {
        switch block.kind {
        case .code: look.code
        case .heading: look.heading
        case .foldHeadline, .foldDetail, .hand, .change: look.quiet
        case .gap: look.caption
        case .reply(_, let ink): ink == .quiet ? look.quiet : look.body
        default: look.body
        }
    }

    private func paragraphAttributes(_ block: TranscriptBlock, body: NSMutableAttributedString) throws -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [
            TranscriptKey.kind: TranscriptParagraph(block.kind).rawValue,
            TranscriptKey.blockID: block.id,
            TranscriptKey.topGap: NSNumber(value: Double(topGap(block))),
            .paragraphStyle: try style(block, body: body),
        ]
        if let group = block.foldGroup { attributes[TranscriptKey.foldGroup] = group }
        switch block.kind {
        case .foldHeadline:
            attributes[TranscriptKey.foldOpens] = block.messageID
        case .user(_, let tag, let note):
            if let tag {
                attributes[TranscriptKey.tagSymbol] = tag.symbol
                attributes[TranscriptKey.tagLabel] = tag.label
                attributes[TranscriptKey.tagAutomated] = NSNumber(value: tag.automated)
            }
            if let note { attributes[TranscriptKey.note] = note }
        case .code(let language, _) where !language.isEmpty:
            attributes[TranscriptKey.language] = language
            if let codeLabel = look.codeLabel {
                attributes[TranscriptKey.languageFontSize] = NSNumber(value: Double(codeLabel.pointSize))
            }
        default:
            break
        }
        return attributes
    }

    private func topGap(_ block: TranscriptBlock) -> CGFloat {
        if case .heading = block.kind, block.lead == .paragraph { return look.headingGap }
        return block.lead.topGap(message: look.messageGap)
    }

    public func style(_ block: TranscriptBlock) throws -> NSParagraphStyle { try style(block, body: nil) }

    private func style(_ block: TranscriptBlock, body: NSMutableAttributedString?) throws -> NSParagraphStyle {
        let gutter = look.gutter, tail = 0 - look.gutter
        switch block.kind {
        case .user(let runs, _, _):
            return try userStyle(body ?? inline(runs, font: look.body, color: look.label))
        case .reply(_, let ink):
            return Self.style(head: gutter, tail: tail,
                              lineSpacing: ink == .quiet ? look.quietLineSpacing(block.role) : look.replyLineSpacing)
        case .heading:
            return Self.style(head: gutter, tail: tail, lineSpacing: look.headingLineSpacing)
        case .quote:
            return Self.style(head: gutter + look.quoteIndent, tail: tail, lineSpacing: look.replyLineSpacing)
        case .listItem(_, let depth, _):
            let first = gutter + look.listIndent(depth)
            let marker = first + look.listMarkerColumn
            let text = marker + look.listMarkerGap
            return Self.style(head: text, first: first, tail: tail, lineSpacing: look.replyLineSpacing)
        case .code:
            let inset = gutter + look.codePad
            return Self.directed(Self.style(head: inset, tail: -inset, lineSpacing: 2), .leftToRight)
        case .change:
            return Self.style(head: gutter, tail: tail, lineSpacing: 2)
        case .foldHeadline, .foldDetail:
            return Self.style(head: gutter + look.foldIndent, tail: tail, lineSpacing: 2)
        case .gap:
            return Self.style(head: gutter, tail: tail, lineSpacing: 0, alignment: .center)
        case .hand where block.role == "assistant":
            return Self.style(head: gutter, tail: tail - look.userSeatRoom, lineSpacing: 2)
        case .hand:
            return Self.style(head: gutter + look.userSeatRoom, tail: tail - look.bubblePadH, lineSpacing: 2, alignment: TranscriptDirection.trailing)
        case .attachment:
            return Self.style(head: gutter, tail: tail, lineSpacing: 0)
        }
    }

    private func userStyle(_ measure: NSMutableAttributedString) -> NSParagraphStyle {
        if measure.length == 0 { measure.append(NSAttributedString(string: " ", attributes: [.font: look.body])) }
        measure.addAttribute(.paragraphStyle, value: Self.style(head: 0, tail: 0, lineSpacing: look.userLineSpacing, alignment: .left),
                             range: NSRange(location: 0, length: measure.length))
        let pad = look.bubblePadH
        let room = width - 2 * look.gutter - look.userSeatRoom - 2 * pad
        let widest = max(1, min(look.userTextMax, room))
#if canImport(AppKit)
        let bounds = measure.boundingRect(with: NSSize(width: widest, height: .greatestFiniteMagnitude),
                                          options: [.usesLineFragmentOrigin, .usesFontLeading])
#else
        let bounds = measure.boundingRect(with: CGSize(width: widest, height: .greatestFiniteMagnitude),
                                          options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
#endif
        let textWidth = min(widest, ceil(bounds.width) + 2)
        let inset = look.gutter + pad
        return Self.style(head: width - inset - textWidth, tail: -inset, lineSpacing: look.userLineSpacing)
    }

    public static func style(head: CGFloat, first: CGFloat? = nil, tail: CGFloat, lineSpacing: CGFloat, alignment: NSTextAlignment = .natural) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.headIndent = head
        style.firstLineHeadIndent = first ?? head
        style.tailIndent = tail
        style.lineSpacing = lineSpacing
        style.alignment = alignment
        style.baseWritingDirection = .natural
        style.tabStops = []
        style.lineBreakStrategy = .hangulWordPriority
        return style
    }

    public func inline(_ runs: [TranscriptRun], font base: TranscriptFont, color: TranscriptColor) throws -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        for run in runs where !run.text.isEmpty {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: try Self.styled(base, bold: run.bold, italic: run.italic, code: run.code), .foregroundColor: color,
            ]
            if run.code { attributes[.writingDirection] = Self.logicalOrder }
            if run.strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link {
                attributes[.link] = link
                try look.styleLink(link, base, &attributes)
            }
            if let place = run.place { attributes[.link] = try look.placeLink(place) }
            if let open = run.open {
                attributes[.link] = try look.openLink(open.id)
                attributes[.underlineStyle] = NSUnderlineStyle.single.union(.patternDot).rawValue
                attributes[.underlineColor] = open.waits ? look.waiting : look.secondary
            }
            out.append(NSAttributedString(string: TranscriptDocument.lineBreaks(run.text), attributes: attributes))
        }
        return out
    }

    public static func styled(_ base: TranscriptFont, bold: Bool, italic: Bool, code: Bool) throws -> TranscriptFont {
        var font = base
        if code {
            font = .monospacedSystemFont(ofSize: (base.pointSize - 1.5).rounded(), weight: bold ? .semibold : .regular)
        } else if bold {
            font = .systemFont(ofSize: base.pointSize, weight: .semibold)
        }
        if italic {
#if canImport(AppKit)
            let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic))
            guard let italicFont = NSFont(descriptor: descriptor, size: font.pointSize) else {
                throw CocoaError(.formatting, userInfo: [NSLocalizedDescriptionKey: "The transcript italic font could not be created."])
            }
            font = italicFont
#else
            guard let slanted = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic)) else {
                throw CocoaError(.formatting, userInfo: [NSLocalizedDescriptionKey: "The transcript italic font could not be created."])
            }
            font = UIFont(descriptor: slanted, size: font.pointSize)
#endif
        }
        return font
    }

    public static func gapLabel(_ date: Date, relativeTo day: Date = Date()) -> String {
        nearDay(date, relativeTo: day).map { $0 + " " + date.formatted(date: .omitted, time: .shortened) }
            ?? date.formatted(date: .abbreviated, time: .shortened)
    }

    public static func dayLabel(_ date: Date, relativeTo day: Date = Date()) -> String {
        nearDay(date, relativeTo: day) ?? date.formatted(date: .abbreviated, time: .omitted)
    }

    private static func nearDay(_ date: Date, relativeTo day: Date) -> String? {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: day) { return "Today" }
        let previousDay = calendar.startOfDay(for: day).addingTimeInterval(-1)
        return calendar.isDate(date, inSameDayAs: previousDay) ? "Yesterday" : nil
    }
}

public struct TranscriptOwnLink: Sendable {
    public static let fold = TranscriptOwnLink(scheme: "nativeagent-fold")
    public static let hand = TranscriptOwnLink(scheme: "nativeagent-hand")
    public static let place = TranscriptOwnLink(scheme: "nativeagent-place")
    public static let open = TranscriptOwnLink(scheme: "nativeagent-open")
    public static let takeBack = TranscriptOwnLink(scheme: "nativeagent-take-back")
    let scheme: String

    public func url(_ id: String) -> String {
        scheme + ":///" + id.utf8.map { unsafe String(format: "%%%02X", $0) }.joined()
    }

    public func id(_ link: Any) -> String? {
        guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)), url.scheme == scheme else { return nil }
        let id = String(url.path.dropFirst())
        return id.isEmpty ? nil : id
    }
}

#if canImport(AppKit)
extension TranscriptLook {
    public static func mac(scale: CGFloat) -> TranscriptLook {
        func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
            Mac.font(size, scale: scale, weight: weight)
        }
        let body = font(Mac.bodySize), quiet = font(Mac.labelSize), heading = font(Mac.titleSize, .semibold)
        let userLineSpacing = lineSpacing(body, leading: 1.3)
        let quietLineSpacing = lineSpacing(quiet, leading: 1.4)
        let listMarkerColumn: CGFloat = 20
        let listMarkerGap = NativeAgentSpacing.sm
        return TranscriptLook(
            gutter: Mac.roomGutter, userSeatRoom: 60, userTextMax: Mac.userBubbleMaxWidth,
            bubblePadH: NativeAgentSpacing.lg, replyLineSpacing: lineSpacing(body, leading: Mac.replyLeading),
            userLineSpacing: userLineSpacing,
            quietLineSpacing: { role in role == "user" ? userLineSpacing : quietLineSpacing },
            listMarkerColumn: listMarkerColumn, listMarkerGap: listMarkerGap,
            listIndent: { depth in CGFloat(min(max(0, depth), 8)) * (listMarkerColumn + listMarkerGap) / 2 },
            quoteIndent: NativeAgentSpacing.md, foldIndent: 18, codePad: NativeAgentSpacing.sm,
            messageGap: Mac.messageGap,
            body: body, quiet: quiet, heading: heading,
            code: .monospacedSystemFont(ofSize: (Mac.labelSize * scale).rounded(), weight: .regular),
            caption: font(Mac.captionSize), foldHeadline: font(Mac.labelSize, .medium),
            codeLabel: font(Mac.captionSize, .medium),
            label: .labelColor, secondary: .secondaryLabelColor, listMarker: .secondaryLabelColor, trouble: { .systemOrange },
            styleLink: { _, _, attributes in attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue },
            foldLink: { group in TranscriptOwnLink.fold.url(group) }, handLink: { message in TranscriptOwnLink.hand.url(message) },
            placeLink: { place in TranscriptOwnLink.place.url(place) }, waiting: .systemTeal,
            headingLineSpacing: lineSpacing(heading, leading: 1.25))
    }
}

extension TranscriptRenderer {
    public static func prepare(_ block: TranscriptBlock, width: Double, scale: Double, day: Date) throws -> TranscriptRenderedParagraph {
        try TranscriptRenderer(width: CGFloat(width), look: .mac(scale: CGFloat(scale))).prepared(block, relativeTo: day)
    }
}
#endif
