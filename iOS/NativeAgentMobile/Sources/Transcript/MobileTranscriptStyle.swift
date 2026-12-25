import Foundation
import NativeAgentShared
import SwiftUI
import UIKit

// Blueprint: | `MobileTranscriptStyle.swift` | The phone's transcript look (UIKit tokens at the reader's text size) for the press's Shared renderer, and action links, the line of what the user held over a message and the place a line of what the agent did opens among them |

enum TranscriptMetrics {
    static let documentInset: CGFloat = NativeAgentSpacing.md
    static let bubblePadH: CGFloat = 14
    static let bubblePadV: CGFloat = 10
    static let userRadius: CGFloat = 18
    static let codePad: CGFloat = NativeAgentSpacing.md
    static let codeRadius: CGFloat = 12
    static let messageGap: CGFloat = NativeAgentSpacing.xl
}

enum TranscriptInk {
    static var userBubble: UIColor {
        UIColor {
            $0.userInterfaceStyle == .dark ? UIColor(red: 0xC2 / 255, green: 0xCC / 255, blue: 0xD4 / 255, alpha: 0.30)
                : UIColor.black.withAlphaComponent(0.11)
        }
    }
    static var userRim: UIColor {
        UIColor { traits in
            if traits.accessibilityContrast == .high { return UIColor.separator.resolvedColor(with: traits) }
            return traits.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.12) : UIColor.black.withAlphaComponent(0.06)
        }
    }
    static var aside: UIColor { UIColor(AlivePalette.secondary) }
    static var codeFill: UIColor { UIColor(AlivePalette.quietFill) }
    static var hairline: UIColor { UIColor(AlivePalette.hairline) }
    static var trouble: UIColor { UIColor(AlivePalette.trouble) }
    static var action: UIColor { UIColor(AlivePalette.needsYou) }
}

enum TranscriptLink: Equatable {
    case fold(String)
    case hand(String)
    case place(String)
    case olderHistory
    case sendNow(UUID)
    case retrySend(UUID)
    case open(String)

    static let scheme = "nativeagent-transcript"

    var url: URL {
        get throws {
            let path: String
            switch self {
            case .fold(let group): path = "/fold/" + group
            case .hand(let message): path = "/hand/" + message
            case .place(let link): path = "/place/" + link
            case .olderHistory: path = "/older"
            case .sendNow(let id): path = "/send-now/" + id.uuidString
            case .retrySend(let id): path = "/retry/" + id.uuidString
            case .open(let place): path = "/open/" + place
            }
            var parts = URLComponents()
            parts.scheme = Self.scheme
            parts.host = ""
            parts.path = path
            guard let url = parts.url else {
                throw CocoaError(.coderInvalidValue, userInfo: [NSLocalizedDescriptionKey: "The transcript action URL could not be encoded."])
            }
            return url
        }
    }

    init?(_ url: URL) {
        guard url.scheme == Self.scheme else { return nil }
        let parts = url.path.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true).map(String.init)
        guard let action = parts.first else { return nil }
        let value = parts.count > 1 ? parts[1] : ""
        switch action {
        case "fold" where !value.isEmpty: self = .fold(value)
        case "hand" where !value.isEmpty: self = .hand(value)
        case "place" where !value.isEmpty: self = .place(value)
        case "older": self = .olderHistory
        case "send-now": guard let id = UUID(uuidString: value) else { return nil }; self = .sendNow(id)
        case "retry": guard let id = UUID(uuidString: value) else { return nil }; self = .retrySend(id)
        case "open" where !value.isEmpty: self = .open(value)
        default: return nil
        }
    }
}

extension TranscriptLook {
    static func phone(category: String) -> TranscriptLook {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(rawValue: category))
        func font(_ style: UIFont.TextStyle, _ weight: UIFont.Weight? = nil) -> UIFont {
            let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
            guard let weight else { return base }
            return .systemFont(ofSize: base.pointSize, weight: weight)
        }
        let quiet = font(.footnote)
        let listMarkerColumn: CGFloat = 20
        let listMarkerGap = NativeAgentSpacing.sm
        return TranscriptLook(
            gutter: 0, userSeatRoom: 48, userTextMax: 560, bubblePadH: TranscriptMetrics.bubblePadH, replyLineSpacing: 6,
            userLineSpacing: 3, quietLineSpacing: { _ in 2 }, listMarkerColumn: listMarkerColumn, listMarkerGap: listMarkerGap,
            listIndent: { depth in CGFloat(min(max(0, depth), 8)) * (listMarkerColumn + listMarkerGap) / 2 },
            quoteIndent: NativeAgentSpacing.md, foldIndent: 18, codePad: TranscriptMetrics.codePad,
            messageGap: TranscriptMetrics.messageGap,
            body: font(.body), quiet: quiet, heading: font(.headline),
            code: .monospacedSystemFont(ofSize: quiet.pointSize, weight: .regular), caption: font(.caption1),
            foldHeadline: quiet, codeLabel: font(.caption2, .medium),
            label: .label, secondary: TranscriptInk.aside, listMarker: TranscriptInk.aside, trouble: { TranscriptInk.trouble },
            styleLink: { link, base, attributes in
                let action = TranscriptLink(link)
                if case .open? = action { return }
                if action != nil {
                    attributes[.font] = try TranscriptRenderer.styled(base, bold: true, italic: false, code: false)
                    attributes[.foregroundColor] = TranscriptInk.action
                } else {
                    attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
            },
            foldLink: { group in try TranscriptLink.fold(group).url },
            handLink: { message in try TranscriptLink.hand(message).url },
            placeLink: { place in try TranscriptLink.place(place).url }, waiting: TranscriptInk.action)
    }
}
