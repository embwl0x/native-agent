#if os(macOS)
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
// Blueprint: | `ReelCompositor.swift` | `ReelCompositor`: one frame of a playing film: the take's own frame as it is where it fits, turned and set whole over black where it does not, or the still or word card its place stands on; `ReelInstruction` says which for one stretch of the film, and `ReelGround` is the one second of dark that lies under places with no film |

final class ReelInstruction: NSObject, AVVideoCompositionInstructionProtocol, Sendable {
    enum Showing: Sendable {
        case film(CMPersistentTrackID, CGAffineTransform)
        case drawn(CMPersistentTrackID, ReelSheets.Sheet)
    }

    let timeRange: CMTimeRange
    let showing: Showing
    let sheets: ReelSheets
    let enablePostProcessing = false
    let containsTweening = true
    let passthroughTrackID = kCMPersistentTrackID_Invalid

    init(_ timeRange: CMTimeRange, _ showing: Showing, _ sheets: ReelSheets) {
        (self.timeRange, self.showing, self.sheets) = (timeRange, showing, sheets)
    }

    var requiredSourceTrackIDs: [NSValue]? {
        switch showing { case .film(let track, _), .drawn(let track, _): [NSNumber(value: track)] }
    }
}

final class ReelCompositor: NSObject, AVVideoCompositing {
    private static let pixels: [String: any Sendable] = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                                                         kCVPixelBufferMetalCompatibilityKey as String: true]
    private let drawing = CIContext(options: [.cacheIntermediates: false])

    var sourcePixelBufferAttributes: [String: any Sendable]? { Self.pixels }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { Self.pixels }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let part = request.videoCompositionInstruction as? ReelInstruction else { return request.finish(with: Sight.undrawn) }
        switch part.showing {
        case .film(let track, let turned):
            guard let frame = request.sourceFrame(byTrackID: track) else { return finish(request, nil) }
            let size = request.renderContext.size, upright = turned.a == 1 && turned.b == 0 && turned.c == 0 && turned.d == 1
            if upright, CVPixelBufferGetWidth(frame) == Int(size.width), CVPixelBufferGetHeight(frame) == Int(size.height) {
                return request.finish(withComposedVideoFrame: frame)
            }
            let turn = CGAffineTransform(a: turned.a, b: -turned.b, c: -turned.c, d: turned.d, tx: 0, ty: 0)
            finish(request, CIImage(cvPixelBuffer: frame).transformed(by: turn))
        case .drawn(_, let sheet):
            Task {
                do { finish(request, CIImage(cgImage: try await part.sheets.picture(sheet))) }
                catch { request.finish(with: error) }
            }
        }
    }

    private func finish(_ request: AVAsynchronousVideoCompositionRequest, _ picture: CIImage?) {
        guard let frame = request.renderContext.newPixelBuffer() else { return request.finish(with: Sight.undrawn) }
        let whole = CGRect(origin: .zero, size: request.renderContext.size), black = CIImage(color: .black).cropped(to: whole)
        var shown = black
        if let picture, picture.extent.width > 0, picture.extent.height > 0 {
            let from = picture.extent, scale = min(whole.width / from.width, whole.height / from.height)
            let place = CGAffineTransform(translationX: -from.minX, y: -from.minY).concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: (whole.width - from.width * scale) / 2, y: (whole.height - from.height * scale) / 2))
            shown = picture.samplingLinear().transformed(by: place).composited(over: black).cropped(to: whole)
        }
        drawing.render(shown, to: frame, bounds: whole, colorSpace: CGColorSpace(name: CGColorSpace.itur_709))
        request.finish(withComposedVideoFrame: frame)
    }
}

enum ReelGround {
    private static let size = CGSize(width: 320, height: 180)

    @concurrent static func file() async throws -> URL {
        let folder = FileManager.default.temporaryDirectory, file = folder.appendingPathComponent("NativeAgent-dark-1s.mp4")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        let coming = folder.appendingPathComponent("NativeAgent-dark-" + UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: coming) }
        let writer = try AVAssetWriter(outputURL: coming, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height)])
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Sight.undrawn }
        writer.startSession(atSourceTime: .zero)
        let dark = try CVMutablePixelBuffer(.init(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
                                                  size: .init(width: Int(size.width), height: Int(size.height))))
        let laid = dark.withUnsafeBuffer { buffer in
            CIContext().render(CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size)), to: buffer)
            return input.isReadyForMoreMediaData && frames.append(buffer, withPresentationTime: .zero)
        }
        guard laid else { throw writer.error ?? Sight.undrawn }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Sight.undrawn }
        do { try FileManager.default.moveItem(at: coming, to: file) } catch CocoaError.fileWriteFileExists {}
        return file
    }
}
#endif
