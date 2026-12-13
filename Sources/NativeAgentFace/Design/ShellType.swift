import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `ShellType.swift` | `ShellType`: the Mac's type scale from caption to page title with its AppKit twin, scaling together with the Mac's text size and an optional reader zoom, plus the page-row and older system-style roles at their exact recipes; `NativeAgentFont` names those older roles |

enum ShellType {
    static let captionSize = TranscriptLook.Mac.captionSize
    static let labelSize = TranscriptLook.Mac.labelSize
    static let railSize: CGFloat = 14
    static let bodySize = TranscriptLook.Mac.bodySize
    static let titleSize: CGFloat = 20
    static let displaySize: CGFloat = 25
    static let pageTitleSize: CGFloat = 44

    static func scaled(_ size: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil, zoom: CGFloat = 1) -> Font {
        Font.system(.body, design: design, weight: weight).scaled(by: size * zoom / labelSize)
    }

    static func appKit(_ size: CGFloat, weight: NSFont.Weight = .regular, zoom: CGFloat = 1) -> NSFont {
        TranscriptLook.Mac.font(size, scale: BoardGeometry.macTextScale * zoom, weight: weight)
    }

    static func appKitMono(_ size: CGFloat, weight: NSFont.Weight = .regular, zoom: CGFloat = 1) -> NSFont {
        .monospacedSystemFont(ofSize: (size * BoardGeometry.macTextScale * zoom).rounded(), weight: weight)
    }

    static let caption = scaled(captionSize)
    static let captionMedium = scaled(captionSize, weight: .medium)
    static let captionSemibold = scaled(captionSize, weight: .semibold)
    static let glyph = captionSemibold
    static let label = scaled(labelSize)
    static let labelMedium = scaled(labelSize, weight: .medium)
    static let labelSemibold = scaled(labelSize, weight: .semibold)
    static let rail = scaled(railSize, weight: .medium)
    static let pageSentence = scaled(railSize)
    static let body = scaled(bodySize)
    static let bodyMedium = scaled(bodySize, weight: .medium)
    static let bodySemibold = scaled(bodySize, weight: .semibold)
    static let composer = body
    static let columnTitle = bodySemibold
    static let sheetTitle = bodySemibold
    static let title = scaled(titleSize, weight: .semibold)
    static let display = scaled(displaySize, weight: .semibold, design: .rounded)
    static let pageTitle = scaled(pageTitleSize, design: .serif)
    static let mono = scaled(labelSize, design: .monospaced)
    static let monoCaption = scaled(captionSize, design: .monospaced)

    static let rowTitle = Font.body.weight(.medium)
    static let rowDetail = Font.callout
    static let rowValue = Font.callout.monospacedDigit()

    static let systemSection = Font.system(.headline, weight: .semibold)
    static let systemBody = Font.system(.body)
    static let systemBadge = Font.system(.caption, weight: .semibold)
    static let systemTag = Font.system(.caption2, weight: .medium)
}

enum NativeAgentFont {
    static let section = ShellType.systemSection
    static let body = ShellType.systemBody
    static let label = ShellType.systemBadge
    static let tag = ShellType.systemTag
}
