import Foundation
import Synchronization
import MacNerves
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import MindCore
import PersistenceCore
import NativeAgentCore
import ProviderRouting
import DeskCore
import NativeAgentShared
import SenseCore
import CoreFoundation
// Blueprint: | `FourVerbPixelAttachment.swift` | Crop before deduplication; bounded JPEGs retain capture provenance; a requested picture ends in one `Verdict`: attached, unchanged or unavailable with its reason; an act's comparable pictures say where the picture changed (its nearest clear change from the act's point), or that it differs only faintly or not at all at the sampled resolution, and crop the picture to a clear change, as evidence, never verification |

final class FourVerbPixelAttachment: Sendable {
    static let maxLongSide = 1024
    static let maxBytes = 150_000

    let turn: Turn
    let invocation: ChatToolInvocation
    let part: String?
    let forced: Bool
    let forAct: Bool
    private struct State {
        var recorded = false
        var frameID = ""
        var capture: MacImageCapture?
        var reason: String?
        var actReason: String?
        var actStep: Int?
        var screenRecording = false
        var image: CGImage?
        var unavailable: String?
        var captureDetail: String?
        var captureRemedy: JSONValue?
        var origin: (x: Double, y: Double) = (0, 0)
        var logicalSize: (width: Double, height: Double) = (0, 0)
        var background = false
        var window = ""
        var region: (name: String, frame: MacAXFrame)?
        var discarded = false
        var imageFrame: JSONValue?
        var change: (line: String, fields: JSONValue)?
    }

    enum PictureChange {
        case unchanged
        case faint(MacAXFrame)
        case changed(MacAXFrame, nearest: MacAXFrame?)
    }
    private let state = Mutex(State())
    private let actResult = Mutex<State?>(nil)

    init(part: String?, forced: Bool, forAct: Bool, turn: Turn, invocation: ChatToolInvocation) {
        self.turn = turn
        self.invocation = invocation
        self.part = part
        self.forced = forced
        self.forAct = forAct
    }

    func record(frameID: String, capture: MacImageCapture?, reason: String?, screenRecording: Bool, image: CGImage?, unavailable: String?,
                origin: (x: Double, y: Double), logicalSize: (width: Double, height: Double),
                background: Bool, window: String, captureDetail: String? = nil, captureRemedy: JSONValue? = nil) {
        state.withLock { state in
            state.recorded = true
            state.frameID = frameID
            state.capture = capture
            state.discarded = false
            state.reason = reason
            state.screenRecording = screenRecording
            state.image = image
            state.unavailable = unavailable
            state.captureDetail = captureDetail
            state.captureRemedy = captureRemedy
            state.origin = origin
            state.logicalSize = logicalSize
            state.background = background
            state.window = window
            state.region = nil
        }
    }

    func focus(name: String, frame: MacAXFrame) {
        state.withLock { $0.region = (name, frame) }
    }

    func discard() {
        state.withLock { state in
            state.discarded = true
            state.image = nil
            state.region = nil
            state.unavailable = state.unavailable ?? "capture_window_changed"
            state.captureDetail = state.captureDetail
                ?? "The window changed between the reading and the picture, so the picture was set aside; the reading above is current. Look again with pixels for a current picture."
        }
    }

    func clearAct() { actResult.withLock { $0 = nil } }

    func selectAct(frameID: String?, before: CGImage?, imageTargeted: Bool, point: MacPointerPosition?, step: Int?,
                   failure: [String: JSONValue]?) {
        guard forAct else { return }
        let earlier = before == nil ? actResult.withLock { result in result.flatMap { kept in kept.actStep == step ? kept.change : nil } } : nil
        var selected = state.withLock { $0 }
        selected.actReason = imageTargeted ? "image-targeted act" : "no effect check met"
        selected.actStep = step
        if frameID == nil || selected.frameID != frameID {
            selected = State(actReason: selected.actReason, actStep: step)
        }
        if let failure {
            selected.image = nil
            selected.unavailable = failure["error"]?.stringValue ?? "capture_failed"
            selected.captureDetail = failure["message"]?.stringValue
            selected.captureRemedy = failure["remedy"]
        }
        selected.change = earlier
        if let image = selected.image {
            let change = before.flatMap { Self.changedRegion(before: $0, after: image,
                origin: selected.origin, logicalSize: selected.logicalSize, point: point) }
            selected.change = change.map { Self.said($0, point: point) } ?? earlier
            if case .changed(let changed, _)? = change {
                selected.region = ("the changed area", changed)
            } else if let point {
                let scope = selected.region
                let acted = MacAXFrame(x: point.x - Self.nearAct, y: point.y - Self.nearAct, w: Self.nearAct * 2, h: Self.nearAct * 2)
                selected.region = ("the acted area", acted)
                if let scope {
                    let a = scope.frame
                    let overlap = CGRect(x: a.x, y: a.y, width: a.w, height: a.h)
                        .intersection(CGRect(x: acted.x, y: acted.y, width: acted.w, height: acted.h))
                    selected.region = overlap.isEmpty ? scope : ("the acted area",
                        MacAXFrame(x: overlap.minX, y: overlap.minY, w: overlap.width, h: overlap.height))
                }
            }
        }
        actResult.withLock { $0 = selected }
    }

    var pictureChange: JSONValue? { forAct ? actResult.withLock { $0?.change?.fields } : nil }

    private static let nearAct = 64.0

    private static func said(_ change: PictureChange, point: MacPointerPosition?) -> (line: String, fields: JSONValue) {
        func n(_ value: Double) -> String { String(Int(value.rounded())) }
        func size(_ area: MacAXFrame) -> String { "a \(n(area.w))×\(n(area.h)) area" }
        func at(_ area: MacAXFrame) -> String { "screen (\(n(area.x)), \(n(area.y)))" }
        switch change {
        case .unchanged:
            return ("No difference detected in the picture at the sampled resolution.", .object(["changed": .bool(false)]))
        case .faint(let area):
            return ("No clear change in the picture: a faint difference in \(size(area)), \(at(area)).",
                    .object(["changed": .bool(false), "faint_area": area.toJSON()]))
        case .changed(let area, let nearest):
            let (relation, place): (String, String) = {
                guard let point, let nearest else { return ("no_act_point", " of the window") }
                let gapX = max(nearest.x - point.x, point.x - (nearest.x + nearest.w), 0)
                let gapY = max(nearest.y - point.y, point.y - (nearest.y + nearest.h), 0)
                let sides = [nearest.y > point.y ? "below" : nearest.y + nearest.h < point.y ? "above" : nil,
                             nearest.x > point.x ? "right of" : nearest.x + nearest.w < point.x ? "left of" : nil].compactMap { $0 }
                let distance = (gapX * gapX + gapY * gapY).squareRoot()
                if distance == 0 { return ("at_act", ", changing right where you acted") }
                if distance <= Self.nearAct { return ("near_act", ", its nearest change just " + sides.joined(separator: " and ") + " where you acted") }
                return ("elsewhere", " elsewhere in the window, not where you acted")
            }()
            return ("The picture changed in \(size(area))\(place), \(at(area)).",
                    .object(["changed": .bool(true), "changed_area": area.toJSON(), "nearest_change": nearest?.toJSON() ?? .null,
                             "relation": .string(relation)]))
        }
    }

    static func region(named part: String, in targets: [MacFourVerbsSupplementalTarget]) -> (name: String, frame: MacAXFrame)? {
        func normalize(_ text: String) -> String {
            text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: "#\"'"))
        }
        let wanted = normalize(part)
        let words = wanted.split(separator: " ")
        let number = words.last.flatMap { Int($0) }
        let prefix = words.dropLast().joined(separator: " ")
        for target in targets where target.sourceAXPath == nil {
            guard let label = target.label?.display else { continue }
            let name = normalize(label)
            if name == wanted || target.aliases.map(normalize).contains(wanted)
                || (number.map { name == "visual region \($0)" } ?? false
                    && ["", "region", "visual region"].contains(prefix)) {
                return (label, target.observedFrame)
            }
        }
        return nil
    }

    var imageFrame: JSONValue? {
        forAct ? actResult.withLock { $0?.imageFrame } : state.withLock { $0.imageFrame }
    }

    struct Verdict: Sendable {
        let line: String
        let fields: JSONValue

        func fromStep(_ step: Int?) -> Verdict {
            guard let step, var fields = self.fields.objectValue else { return self }
            fields["step"] = .int(Int64(step))
            return Verdict(line: "Step \(step). " + line, fields: .object(fields))
        }

        static func delivered(_ line: String, unchanged: Bool = false) -> Verdict {
            Verdict(line: line, fields: .object(["status": .string(unchanged ? "unchanged" : "attached")]))
        }

        static func unavailable(_ reason: String, _ line: String) -> Verdict {
            Verdict(line: line, fields: .object(["status": .string("unavailable"), "reason": .string(reason)]))
        }
    }

    func attach() -> Verdict? {
        if forAct {
            return actResult.withLock { result in
                guard var selected = result else { return nil }
                let change = selected.change
                let verdict = attach(&selected).map { found in
                    change.map { Verdict(line: $0.line + " " + found.line, fields: found.fields) } ?? found
                }?.fromStep(selected.actStep)
                result = selected
                return verdict
            }
        }
        return state.withLock { state in attach(&state) }
    }

    private func attach(_ state: inout State) -> Verdict? {
        state.imageFrame = nil
        guard state.recorded else {
            guard forced || state.actReason != nil else { return nil }
            let reason = state.unavailable ?? "capture_identity_unavailable"
            let remedy = state.captureRemedy.flatMap { try? $0.serialize(pretty: false) } ?? ""
            return .unavailable(reason,
                "Pixels (\(state.actReason ?? "pixels:true")): \(reason). \(state.captureDetail ?? "") No image was attached. \(remedy)")
        }
        guard state.reason != nil || forced || state.actReason != nil else { return nil }
        let why = state.reason.map { "thin accessibility: \($0)" } ?? state.actReason ?? "pixels:true"
        guard state.screenRecording else {
            return .unavailable("screen_recording_not_trusted", """
                Pixels (\(why)): screen_recording_not_trusted. No image was attached or permission prompt opened. The text read above retains \
                its stated coverage. Request app {action:\"permissions.request\",args:{capability:\"privacy:screenRecording\",why:\"Allow NativeAgent to \
                see the screen?\"}}; the user decides.
                """)
        }
        guard !state.discarded else {
            return .unavailable("capture_window_changed", """
                Pixels (\(why)): capture_window_changed. The window changed during capture; no image was attached. The text read above retains \
                its stated coverage. Use mac.look for the affected app to inspect its current state.
                """)
        }
        guard let image = state.image else {
            let recovery = state.captureRemedy.flatMap { try? $0.serialize(pretty: false) }
                ?? "Inspect the affected app's menu with mac.menu; correct the capture failure before another image request."
            return .unavailable(state.unavailable ?? "capture_failed", """
                Pixels (\(why)): \(state.unavailable ?? "capture_failed"). \(state.captureDetail ?? "No usable image was returned.") No image was attached. \
                The text read above retains its stated coverage. \(recovery)
                """)
        }
        guard invocation.imageSink != nil else {
            return .unavailable("image_delivery_unavailable", """
                Pixels (\(why)): image_delivery_unavailable. This call cannot carry an image. The text read above retains its stated coverage; \
                request pixels from a model turn's call if an image is needed.
                """)
        }
        let region = state.region
        var scope = "the window"
        if let region { scope = "\(region.name), cropped at higher detail" }
        var source = (image: image, origin: state.origin, logicalSize: state.logicalSize)
        if let region {
            let padX = max(24, region.frame.w * 0.25), padY = max(24, region.frame.h * 0.25)
            guard let crop = VisionImageCropper.crop(
                image,
                to: MacAXFrame(x: region.frame.x - padX, y: region.frame.y - padY,
                               w: region.frame.w + padX * 2, h: region.frame.h + padY * 2),
                origin: state.origin, logicalSize: state.logicalSize
            ) else {
                return .unavailable("region_crop_failed",
                    "Pixels (\(why)): region_crop_failed. The requested region could not be cropped; no image was attached.")
            }
            source = (crop.image, crop.origin, crop.logicalSize)
        }
        let key = state.window + "|" + (region?.name ?? "")
        let geometryKey = [source.origin.x, source.origin.y, source.logicalSize.width, source.logicalSize.height]
            .map { String($0) }.joined(separator: "|")
        let size = Self.rasterSize(source.image, longSide: Self.maxLongSide)
        guard var fingerprintBytes = Self.pixelBytes(source.image, width: size.width, height: size.height) else {
            return .unavailable("image_undecodable", "Pixels (\(why)): the masked region could not be read.")
        }
        fingerprintBytes.append(contentsOf: "|\(source.image.width)x\(source.image.height)|\(geometryKey)".utf8)
        let fingerprint = SHA256Hex.of(fingerprintBytes)
        let execution = forced ? nil : turn.execution
        if let attached = execution?.attachedPixelFrame(window: key, fingerprint: fingerprint),
           let previous = MacImageFrames.frame(attached.frameID, turn: turn) {
            let old = previous.geometry
            let frame = MacImageFrames.remember(MacScreenViewGeometry(bounds: old.bounds,
                pixelWidth: old.pixelWidth, pixelHeight: old.pixelHeight, capture: state.capture), id: state.frameID, turn: turn, makeDefault: !forAct)
            state.imageFrame = frame.fields
            execution?.notePixelsAttached(window: key, fingerprint: fingerprint, frameID: state.frameID)
            if forAct {
                return .delivered(Self.actClause(attached.imageID, width: old.pixelWidth, height: old.pixelHeight, area: region?.name,
                    bounds: old.bounds) + " It is unchanged; point at it with image:\"\(state.frameID)\".", unchanged: true)
            }
            return .delivered("Pixels (\(why)): \(scope) is unchanged. " + LocalToolImage.replyHint(attached.imageID) + " " + frame.words,
                unchanged: true)
        }
        guard let jpeg = Self.boundedJPEG(source.image) else {
            return .unavailable("image_too_large", "Pixels (\(why)): the image could not be fitted under \(Self.maxBytes / 1000) KB; none was attached.")
        }
        let parts = state.window.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        let app = parts.count > 1 && !parts[1].isEmpty ? parts[1] : parts.first ?? "the window"
        let title = parts.count > 2 && !parts[2].isEmpty && parts[2] != app ? " “" + parts[2] + "”" : ""
        let name = LocalToolImage.screenshotName(of: app + title + (region.map { ", " + $0.name } ?? ""), source: key)
        let delivered = LocalToolImage.deliverPNG(jpeg.data, name: name, id: state.frameID,
            width: jpeg.width, height: jpeg.height, mediaType: "image/jpeg", sink: invocation.imageSink)
        let reply = ToolResult(delivered)
        guard case .object(let result) = delivered, reply.said("ok"), reply.status == result["status"]?.stringValue else {
            if let cause = reply.failure { return .unavailable("image_delivery_failed", "Pixels (\(why)): \(cause) No image was attached.") }
            return .unavailable("image_delivery_unconfirmed", "Pixels (\(why)): the image delivery verdict was unreadable. No attachment was confirmed.")
        }
        let placement = state.background ? "captured where it sits, nothing raised" : "the front window as shown"
        let attached = """
            Pixels attached (\(why)): one \(jpeg.width)×\(jpeg.height) JPEG, \(max(1, jpeg.data.count / 1000)) KB, of \(scope) (\(placement)). \
            It follows this result. \(LocalToolImage.replyHint(state.frameID))
            """
        let bounds = MacAXFrame(x: source.origin.x, y: source.origin.y, w: source.logicalSize.width, h: source.logicalSize.height)
        let said = forAct ? Self.actClause(state.frameID, width: jpeg.width, height: jpeg.height, area: region?.name,
            bounds: bounds) : attached
        guard source.logicalSize.width > 0, source.logicalSize.height > 0 else { return .delivered(said) }
        let frame = MacImageFrames.remember(MacScreenViewGeometry(bounds: bounds,
            pixelWidth: jpeg.width, pixelHeight: jpeg.height, capture: state.capture), id: state.frameID, turn: turn, makeDefault: !forAct)
        state.imageFrame = frame.fields
        turn.execution?.notePixelsAttached(window: key, fingerprint: fingerprint, frameID: state.frameID, image: name)
        return .delivered(forAct ? said : attached + " " + frame.words)
    }

    private static func actClause(_ id: String, width: Int, height: Int, area: String?, bounds: MacAXFrame) -> String {
        let said = "Picture \(id): \(width)×\(height) of \(area ?? "the window")"
        let b = bounds
        guard [b.x, b.y, b.w, b.h].allSatisfy(\.isFinite), b.w > 0, b.h > 0 else { return said + "." }
        func n(_ value: Double) -> String { value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value) }
        let scale = Double(width) / b.w
        return said + ", screen (\(n(b.x)), \(n(b.y))) \(n(b.w))×\(n(b.h))" + (abs(scale - 1) < 0.01 ? "" : ", \(n(scale)) px per point") + "."
    }

    private static func rasterSize(_ image: CGImage, longSide: Int) -> (width: Int, height: Int) {
        let scale = min(1, Double(longSide) / Double(max(image.width, image.height)))
        return (max(1, Int((Double(image.width) * scale).rounded())),
                max(1, Int((Double(image.height) * scale).rounded())))
    }

    private static func pixelBytes(_ image: CGImage, width: Int, height: Int) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return withExtendedLifetime(context) {
            guard let pixels = unsafe context.data else { return nil }
            return unsafe Data(bytes: pixels, count: width * height * 4)
        }
    }

    private static func changedRegion(before: CGImage, after: CGImage, origin: (x: Double, y: Double),
                                      logicalSize: (width: Double, height: Double), point: MacPointerPosition?) -> PictureChange? {
        guard before.width == after.width, before.height == after.height,
              logicalSize.width > 0, logicalSize.height > 0 else { return nil }
        let scale = min(1, 256.0 / Double(max(after.width, after.height)))
        let width = max(1, Int(Double(after.width) * scale)), height = max(1, Int(Double(after.height) * scale))
        guard let old = pixelBytes(before, width: width, height: height),
              let new = pixelBytes(after, width: width, height: height) else { return nil }
        let dx = logicalSize.width / Double(width), dy = logicalSize.height / Double(height)
        func cell(_ x: Int, _ y: Int) -> MacAXFrame { MacAXFrame(x: origin.x + Double(x) * dx, y: origin.y + Double(y) * dy, w: dx, h: dy) }
        var clear = (left: width, top: height, right: -1, bottom: -1)
        var faint = (left: width, top: height, right: -1, bottom: -1)
        var nearest: (distance: Double, cell: MacAXFrame)?
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let difference = max(abs(Int(old[offset]) - Int(new[offset])), abs(Int(old[offset + 1]) - Int(new[offset + 1])),
                                     abs(Int(old[offset + 2]) - Int(new[offset + 2])))
                guard difference > 0 else { continue }
                if difference > 12 {
                    clear = (min(clear.left, x), min(clear.top, y), max(clear.right, x), max(clear.bottom, y))
                    if let point {
                        let sample = cell(x, y)
                        let gapX = max(sample.x - point.x, point.x - (sample.x + sample.w), 0)
                        let gapY = max(sample.y - point.y, point.y - (sample.y + sample.h), 0)
                        let distance = gapX * gapX + gapY * gapY
                        if nearest.map({ distance < $0.distance }) ?? true { nearest = (distance, sample) }
                    }
                } else {
                    faint = (min(faint.left, x), min(faint.top, y), max(faint.right, x), max(faint.bottom, y))
                }
            }
        }
        func area(_ box: (left: Int, top: Int, right: Int, bottom: Int)) -> MacAXFrame {
            MacAXFrame(x: origin.x + Double(box.left) * dx, y: origin.y + Double(box.top) * dy,
                       w: Double(box.right - box.left + 1) * dx, h: Double(box.bottom - box.top + 1) * dy)
        }
        if clear.left <= clear.right { return .changed(area(clear), nearest: nearest?.cell) }
        return faint.left <= faint.right ? .faint(area(faint)) : .unchanged
    }

    static func boundedJPEG(_ image: CGImage) -> (data: Data, width: Int, height: Int)? {
        let longest = max(image.width, image.height)
        guard longest > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var side = min(maxLongSide, longest)
        while side > 0 {
            let (width, height) = rasterSize(image, longSide: side)
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let scaled = context.makeImage() else { return nil }
            for quality in [0.8, 0.65, 0.5, 0.4] {
                let encoded = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(
                    encoded, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
                CGImageDestinationAddImage(destination, scaled,
                    [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                if CGImageDestinationFinalize(destination), encoded.length > 0, encoded.length <= maxBytes {
                    return (encoded as Data, width, height)
                }
            }
            guard side >= 128 else { return nil }
            side = side * 3 / 4
        }
        return nil
    }
}
