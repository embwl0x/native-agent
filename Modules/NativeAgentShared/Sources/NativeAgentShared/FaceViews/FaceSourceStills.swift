import CoreGraphics
import Foundation
import ImageIO
import Observation
// Blueprint: | `FaceSourceStills.swift` | `FaceSourceStills`: the pictures a view or canvas image shows, loaded once per admitted source and version off the main actor, four at a time (a granted file read through its bookmark, an http(s) picture fetched with no cookies, cache or credentials, each stopped as it reads past 64 MB) and decoded by ImageIO as a thumbnail no longer than 2048 pixels (an animated picture keeps its bytes to play only within 16 MB, 600 frames and 2048 pixels, else its first frame), held while a view shows it, the newest 64 kept, an abandoned load cancelled, a failure kept as its words |

@MainActor @Observable public final class FaceSourceStills {
    public struct Still: @unchecked Sendable {
        public let image: CGImage
        public let animated: Data?
    }

    public enum State: Sendable {
        case loading
        case ready(Still)
        case failed(String)
    }

    public static let shared = FaceSourceStills()
    private static let kept = 64
    private static let parallel = 4
    nonisolated private static let animatedBytes = 16 * 1024 * 1024
    nonisolated private static let animatedFrames = 600
    private var held: [String: State] = [:]
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var pins: [String: Int] = [:]
    @ObservationIgnored private var loads: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var running = 0
    @ObservationIgnored private var queued: [CheckedContinuation<Void, Never>] = []

    public func state(_ seen: PartFace.Seen) -> State? { held[seen.key] }

    public func states(_ seen: [PartFace.Seen]) -> [String: State] {
        var states: [String: State] = [:]
        for source in seen { states[source.key] = held[source.key] }
        return states
    }

    public func hold(_ seen: [PartFace.Seen]) {
        for source in seen where source.still {
            pins[source.key, default: 0] += 1
            order.removeAll { $0 == source.key }
            if held[source.key] != nil { order.append(source.key) }
            want(source)
        }
    }

    public func release(_ seen: [PartFace.Seen]) {
        for source in seen where source.still {
            let left = (pins[source.key] ?? 1) - 1
            pins[source.key] = left > 0 ? left : nil
        }
        trim()
    }

    public func loaded(_ seen: [PartFace.Seen]) async {
        for source in seen { await loads[source.key]?.value }
    }

    private func want(_ seen: PartFace.Seen) {
        let key = seen.key
        guard held[key] == nil else { return }
        held[key] = .loading
        order.append(key)
        loads[key] = Task { [weak self] in
            guard let self else { return }
            await self.slot()
            defer { self.free() }
            guard !Task.isCancelled else { return }
            let state = await Self.load(seen)
            guard !Task.isCancelled, self.held[key] != nil else { return }
            self.held[key] = state
            self.loads[key] = nil
        }
        trim()
    }

    private func trim() {
        var excess = order.count - Self.kept
        for key in order where pins[key] == nil {
            if case .loading? = held[key] { drop(key) } else if excess > 0 { drop(key) } else { continue }
            excess -= 1
        }
    }

    private func drop(_ key: String) {
        loads.removeValue(forKey: key)?.cancel()
        held[key] = nil
        order.removeAll { $0 == key }
    }

    private func slot() async {
        guard running >= Self.parallel else { running += 1; return }
        await withCheckedContinuation { queued.append($0) }
    }

    private func free() {
        if queued.isEmpty { running -= 1 } else { queued.removeFirst().resume() }
    }

    @concurrent nonisolated private static func load(_ seen: PartFace.Seen) async -> State {
        do {
            let data = try await bytes(seen)
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                return .failed("I couldn't read \(seen.name) as a picture.")
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: PartFace.Viewport.stillPixels,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return .failed("I couldn't decode \(seen.name).")
            }
            let frames = CGImageSourceGetCount(source)
            let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let longest = max(facts?[kCGImagePropertyPixelWidth] as? Int ?? .max, facts?[kCGImagePropertyPixelHeight] as? Int ?? .max)
            let plays = frames > 1 && frames <= animatedFrames && data.count <= animatedBytes && longest <= PartFace.Viewport.stillPixels
            return .ready(Still(image: image, animated: plays ? data : nil))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    @concurrent nonisolated private static func bytes(_ seen: PartFace.Seen) async throws -> Data {
        let limit = PartFace.Viewport.stillBytes
        let tooLarge = PartCallError(code: "view_too_large", message: "\(seen.name) is past the 64 MB a picture may be.")
        if let address = seen.url, let url = URL(string: address) {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCredentialStorage = nil
            configuration.urlCache = nil
            configuration.timeoutIntervalForRequest = 30
            let session = URLSession(configuration: configuration)
            defer { session.finishTasksAndInvalidate() }
            let (stream, response) = try await session.bytes(from: url)
            if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
                throw PartCallError(code: "view_load_failed", message: "\(seen.name) answered \(status), so it shows nothing.")
            }
            guard response.expectedContentLength <= Int64(limit) else { throw tooLarge }
            var data = Data()
            data.reserveCapacity(Int(max(0, response.expectedContentLength)))
            for try await byte in stream {
                data.append(byte)
                guard data.count <= limit else { throw tooLarge }
            }
            return data
        }
        #if os(macOS)
        guard let grant = seen.grant else {
            throw PartCallError(code: "view_unshared", message: "I was given no file for \(seen.name).")
        }
        let url: URL
        do { url = try grant.resolveURL() } catch {
            throw PartCallError(code: "view_moved", message: "\(seen.name) moved or changed since it was shown.")
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            data.append(chunk)
            guard data.count <= limit else { throw tooLarge }
        }
        return data
        #else
        throw PartCallError(code: "view_mac_only", message: "\(seen.name) opens on the Mac.")
        #endif
    }
}
