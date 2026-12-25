import AppKit
import NativeAgentShared
import Observation
// Blueprint: | `StandingPicture.swift` | One file across tiles, strips, the open piece, comparison and Look. Viewers and captures share a read per revision, size and appearance until the last leaves. A new announcement retires every size together. The old drawing may stand until the first new size lands, but only the announced revision is ready. A failure clears the picture everywhere. |

@MainActor @Observable
final class StandingPicture {
    struct Size: Hashable, Sendable {
        let side: Int
        var dark = false
    }

    struct Source {
        let revision: String
        let draw: @MainActor (Size) async throws -> CGImage
    }

    typealias Read = @MainActor () async throws -> Source

    @MainActor private final class Interest {
        let latest = LatestRead()
        var work: Task<Void, Never>?
        var viewers = 0

        func cancel() {
            latest.write {
                work?.cancel()
                work = nil
            }
        }
    }

    private(set) var gone: String?
    private(set) var announced: String?
    private var drawn: String?
    private var images: [Size: NSImage] = [:]
    private var kept: Set<Size> = []
    @ObservationIgnored private var wanted: [Size: Interest] = [:]
    private let id: String
    private static var met: [String: StandingPicture] = [:]

    private init(_ id: String) { self.id = id }

    static func of(_ id: String) -> StandingPicture {
        if let picture = met[id] { return picture }
        let picture = StandingPicture(id)
        met[id] = picture
        return picture
    }

    static func letGo(of family: String, except standing: Set<String>, saying words: String) {
        for (id, picture) in met where id.hasPrefix(family) && !standing.contains(id) { picture.letGo(words) }
    }

    var current: Bool { drawn == announced && !kept.isEmpty }

    func ready(for revision: String) -> Bool {
        announced == revision && current && image() != nil
    }

    func image(dark: Bool = false) -> NSImage? {
        for size in kept.union(images.keys).sorted(by: { $0.side > $1.side }) where size.dark == dark {
            if let image = images[size] ?? held(size) { return image }
        }
        return dark ? image() : nil
    }

    func show(_ size: Size, once: Bool = false, _ read: @escaping Read) async {
        guard !Task.isCancelled else { return }
        if wanted.isEmpty, gone != nil {
            announced = nil
            gone = nil
        }
        let interest = wanted[size] ?? Interest()
        wanted[size] = interest
        interest.viewers += 1
        defer {
            interest.viewers -= 1
            if interest.viewers == 0 {
                interest.cancel()
                wanted[size] = nil
                images[size] = nil
            }
        }
        let changes = Observations { (self.announced, self.gone, once && self.current && self.images[size] != nil) }
        for await _ in changes {
            guard !Task.isCancelled else { return }
            if gone == nil { start(size, interest, read) }
            if once, gone != nil || current && images[size] != nil { return }
        }
    }

    private func start(_ size: Size, _ interest: Interest, _ read: @escaping Read) {
        guard interest.work == nil else { return }
        if current {
            if images[size] != nil { return }
            if let image = held(size) {
                images[size] = image
                return
            }
        }
        let ticket = interest.latest.begin()
        interest.work = Task {
            defer { interest.latest.retire(ticket) }
            do {
                try Task.checkCancellation()
                let source = try await read()
                guard interest.latest.canPublish(ticket) else { return }
                if announced != source.revision {
                    hear(source.revision, keeping: interest)
                    for (other, viewer) in wanted where viewer !== interest {
                        start(other, viewer) { source }
                    }
                }
                let pixels = try await source.draw(size)
                interest.latest.publish(ticket) {
                    interest.work = nil
                    if !current { images = [:] }
                    drawn = source.revision
                    let image = NSImage(cgImage: pixels, size: .zero)
                    DecodedImages.keep(image, for: key(size))
                    kept.insert(size)
                    images[size] = image
                }
            } catch {
                interest.latest.publish(ticket) {
                    interest.work = nil
                    letGo(error.localizedDescription)
                }
            }
        }
    }

    func hear(_ now: String) { hear(now, keeping: nil) }

    private func hear(_ now: String, keeping reader: Interest?) {
        guard gone != nil || announced != now else { return }
        invalidate(except: reader)
        announced = now
        gone = nil
    }

    func letGo(_ words: String) {
        guard gone != words else { return }
        invalidate()
        images = [:]
        drawn = nil
        gone = words
    }

    private func invalidate(except reader: Interest? = nil) {
        for interest in wanted.values where interest !== reader && interest.work != nil { interest.cancel() }
        for size in kept { DecodedImages.drop(key(size)) }
        kept = []
    }

    private func held(_ size: Size) -> NSImage? { kept.contains(size) ? DecodedImages.held(key(size)) : nil }

    private func key(_ size: Size) -> NSString { "\(id) \(drawn ?? "") \(size.side)\(size.dark ? " dark" : "")" as NSString }
}
