import Foundation
import CoreGraphics
import MacNerves
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacScreenPreviewBus.swift` | Shared masked screen previews, capture geometry and bounded read text; source replacement clears stale content. |

public struct MacScreenPreviewUpdate: Sendable {
    public let image: CGImage?
    public let readText: String?
    public let caption: String?
    public let at: Date
    public let replacesImage: Bool

    public init(image: CGImage?, caption: String?, at: Date, replacesImage: Bool = false, readText: String? = nil) {
        self.image = image
        self.readText = image == nil ? readText.flatMap(MacScreenPreviewReadText.screenful) : nil
        self.caption = caption
        self.at = at
        self.replacesImage = replacesImage
    }
}

public enum MacScreenPreviewReadText {
    public static let maxLines = 24
    private static let maxCharacters = 80 * maxLines

    public static func screenful(_ text: String) -> String? {
        let bounded = String(text.prefix(maxCharacters)).replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).prefix(maxLines).joined(separator: "\n")
        return bounded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : bounded
    }
}

public enum MacScreenPreviewCaption {
    static let maxTargetChars = 48

    static let withheldTarget = "a hidden field"

    public static func intent(tool: String, input: [String: JSONValue]) -> String? {
        switch tool {
        case "screen":
            return nil
        case "act":
            let verb = input["verb"]?.stringValue?.lowercased() ?? ""
            let target = safeTarget(input["target"]?.stringValue)
            return act(verb: verb, target: target)
        case "go":
            let name = safeTarget(input["name"]?.stringValue ?? input["target"]?.stringValue)
            return name.isEmpty ? "About to open something" : "About to open \(name)"
        case "wait":
            let until = safeTarget(input["until"]?.stringValue)
            return until.isEmpty ? "Waiting" : "Waiting for \(until)"
        default:
            return nil
        }
    }

    public static func settled(tool: String, input: [String: JSONValue], reply: MacFourVerbsReply) -> String? {
        switch tool {
        case "act":
            let verb = input["verb"]?.stringValue?.lowercased() ?? ""
            let target = safeTarget(input["target"]?.stringValue)
            let what = target.isEmpty ? "the screen" : target
            let forms = wordForms(verb)
            return reply.ok ? "\(forms.past) \(what)" : "Could not \(forms.plain) \(what)"
        case "go":
            let name = safeTarget(input["name"]?.stringValue ?? input["target"]?.stringValue)
            guard !name.isEmpty else { return nil }
            switch reply.detail["status"]?.stringValue {
            case "running": return "\(name) is already running"
            case "launched": return "Launched \(name)"
            case "focused": return "Focused \(name)"
            case "opened": return "Open request accepted for \(name)"
            default:
                if reply.detail["observed_destination"] == .bool(true) { return "\(name) is in view" }
                return reply.ok ? nil : "Could not confirm arrival at \(name)"
            }
        default:
            return nil
        }
    }

    static func wordForms(_ verb: String) -> (past: String, plain: String) {
        switch verb {
        case "click": return ("Clicked", "click")
        case "open": return ("Opened", "open")
        case "type": return ("Typed into", "type into")
        case "select": return ("Selected", "select")
        case "toggle": return ("Switched", "switch")
        case "scroll": return ("Scrolled", "scroll")
        case "dismiss": return ("Dismissed", "dismiss")
        case "hover": return ("Hovered over", "hover over")
        case "move": return ("Moved to", "move to")
        case "drag": return ("Dragged", "drag")
        case "hold": return ("Held", "hold")
        case "key": return ("Pressed", "press")
        default: return ("Finished on", "act on")
        }
    }

    public static func looking(at appName: String?) -> String {
        let name = safeTarget(appName)
        return name.isEmpty ? "Looking at the screen" : "Looking at \(name)"
    }

    public static func browser(activity: String, title: String?, url: String?) -> String {
        let site = safeTarget(url.flatMap { URL(string: $0)?.host })
        let title = safeTarget(title)
        return activity + " " + (site.isEmpty ? "in Chrome" : site) + (title.isEmpty ? "" : " — " + title)
    }

    public static func unavailable(_ reason: String) -> String {
        "preview unavailable: " + safeTarget(reason)
    }

    static func act(verb: String, target: String) -> String {
        let what = target.isEmpty ? "the screen" : target
        return "About to \(wordForms(verb).plain) \(what)"
    }

    static func safeTarget(_ raw: String?) -> String {
        guard let raw else { return "" }
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return "" }
        if MacScreenViewTextRedaction.standaloneSecretReason(collapsed) != nil {
            return withheldTarget
        }
        guard collapsed.count > maxTargetChars else { return collapsed }
        return String(collapsed.prefix(maxTargetChars - 1)) + "\u{2026}"
    }
}

public enum MacScreenPreviewFrame {
    public static let maxWidth = 960

    public static func previewImage(from image: CGImage, painting geometry: JSONValue) -> CGImage? {
        guard let fields = geometry.objectValue,
              let width = fields["width"]?.numberValue(coercingStrings: false, finiteOnly: true), width > 0,
              let height = fields["height"]?.numberValue(coercingStrings: false, finiteOnly: true), height > 0,
              let rects = fields["rects"]?.arrayValue,
              image.width > 0, image.height > 0,
              image.width <= 32_000_000 / image.height,
              let context = CGContext(data: nil, width: image.width, height: image.height,
                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }

        let pixelWidth = Double(image.width), pixelHeight = Double(image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.setFillColor(gray: 24.0 / 255.0, alpha: 1)
        for value in rects {
            guard let rect = value.objectValue,
                  let x = rect["x"]?.numberValue(coercingStrings: false, finiteOnly: true), x >= 0, x <= width,
                  let y = rect["y"]?.numberValue(coercingStrings: false, finiteOnly: true), y >= 0, y <= height,
                  let w = rect["width"]?.numberValue(coercingStrings: false, finiteOnly: true), w > 0, w <= width - x,
                  let h = rect["height"]?.numberValue(coercingStrings: false, finiteOnly: true), h > 0, h <= height - y else { return nil }
            let left = max(0, (x / width * pixelWidth).rounded(.down) - 2)
            let top = max(0, (y / height * pixelHeight).rounded(.down) - 2)
            let right = min(pixelWidth, ((x + w) / width * pixelWidth).rounded(.up) + 2)
            let bottom = min(pixelHeight, ((y + h) / height * pixelHeight).rounded(.up) + 2)
            context.fill(CGRect(x: left, y: pixelHeight - bottom, width: right - left, height: bottom - top))
        }
        guard let masked = context.makeImage() else { return nil }
        return previewImage(from: masked)
    }

    public static func previewImage(from image: CGImage) -> CGImage? {
        guard image.width > 0, image.height > 0 else { return nil }

        let scale = min(1, Double(maxWidth) / Double(image.width))
        let targetW = max(1, Int((Double(image.width) * scale).rounded()))
        let targetH = max(1, Int((Double(image.height) * scale).rounded()))

        guard let context = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }

        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

        return context.makeImage()
    }
}
