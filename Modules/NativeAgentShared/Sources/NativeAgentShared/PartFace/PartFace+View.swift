import Foundation
import UniformTypeIdentifiers
// Blueprint: | `PartFace+View.swift` | A view: one source of pixels the agent names with `src` (a file on this Mac, an http(s) address, a Make piece, or the path or address a read gives through bind), drawn at its section's full width or as a canvas image; its grammar, its medium decided by what it names (a picture, a movie, a document Quick Look shows, a live page, a piece; an address with no telling extension is a page, a picture where a picture is asked for), its frame from aspect or height before any pixel arrives, what the core admitted for each source or why not, the live budget a pane and all panes keep, and its reading |

extension PartFace {
    public enum Origin: Sendable, Equatable {
        case file(String)
        case remote(URL)
        case piece(String, Int?)
    }

    public struct Seen: Codable, Sendable, Equatable {
        public var medium: String
        public var name: String
        public var grant: ResourceGrant?
        public var url: String?
        public var piece: String?
        public var version: String?
        public var place: String?
        public var refused: String?

        public init(medium: String, name: String, grant: ResourceGrant? = nil, url: String? = nil, piece: String? = nil,
                    version: String? = nil, refused: String? = nil) {
            self.medium = medium; self.name = name; self.grant = grant; self.url = url; self.piece = piece
            self.version = version; self.refused = refused
        }

        public static func refusing(_ src: String, _ why: String) -> Seen {
            Seen(medium: src.hasPrefix("piece:") ? "piece" : Viewport.medium(of: src, remote: src.hasPrefix("http")),
                 name: Binder.excerpt(src), refused: why)
        }

        public var key: String {
            (url ?? grant?.id.uuidString ?? piece.map { "piece:" + $0 } ?? name) + "@" + (version ?? "")
        }

        var picture: Seen {
            var picture = self
            if url != nil, medium == "page" { picture.medium = "still" }
            return picture
        }

        public var live: Bool { refused == nil && (medium == "motion" || medium == "page") }
        public var still: Bool { refused == nil && (medium == "still" || (medium == "piece" && grant != nil)) }

        public var said: String {
            let kind = switch medium {
            case "still": "picture"
            case "motion": "movie"
            case "page": "live page"
            case "document": "document"
            case "piece": "Make piece"
            default: "source"
            }
            let named = kind + " " + name + (medium == "piece" ? version.map { " v" + $0 } ?? "" : "")
            guard let refused else { return named }
            return named + ", not shown: " + refused
        }
    }

    public struct Viewport: Codable, Sendable, Equatable {
        public static let fields: Set<String> = ["src", "fit", "aspect", "height", "r", "caption", "alt", "controls", "loop", "muted",
                                                 "poster", "bind"]
        public static let fits = ["contain", "cover"]
        public static let aspects: ClosedRange<Double> = 0.2...5
        public static let heights: ClosedRange<Double> = 40...2000
        public static let radii: ClosedRange<Double> = 0...60
        public static let srcLimit = 2048
        public static let wordLimit = 200
        public static let faceLimit = 12
        public static let imageLimit = 24
        public static let liveLimit = 4
        public static let liveAcross = 8
        public static let stillPixels = 2048
        public static let stillBytes = 64 * 1024 * 1024
        public static let defaultAspect = 1.6
        public static let shape = "A view is {kind:\"view\", key, view:{src, fit?, aspect?|height?, r?, caption?, alt?, controls?, loop?, "
            + "muted?, poster?, bind?:{src}}}: src is one string naming where its pixels come from, a file on this Mac (/path, ~/path or "
            + "file://), an http(s) address, or piece:<ref> (piece:<ref>/<n> for one version); a picture or movie draws as itself, a "
            + "document as Quick Look shows it, any other web address as a live page the user can scroll and click, a piece as Make "
            + "shows it. bind:{src:'reads.<name>.value.<key>'} takes src from a read instead, drawn again when the read moves. fit "
            + "contain (the default) or cover; aspect (width over height, 0.2 to 5, default 1.6) or height (40 to 2000 points) sets its "
            + "frame before any pixel arrives; r its corner radius (0 to 60); caption one line under it; alt what it shows, for "
            + "VoiceOver and your reading; a movie takes controls (true), loop and muted (true: nothing sounds unless the user starts "
            + "it) and poster, a picture src shown until it plays. E.g. {kind:\"view\", key:\"shot\", view:{src:\"~/Desktop/shot.png\", "
            + "alt:\"The build error\"}}."

        public var src: String?
        public var fit: String?
        public var aspect: Double?
        public var height: Double?
        public var r: Double?
        public var caption: String?
        public var alt: String?
        public var controls: Bool?
        public var loop: Bool?
        public var muted: Bool?
        public var poster: String?
        public var bind: [String: String]?
        public var stale: [String: String]?
        public var seen: Seen?
        public var posterSeen: Seen?

        public static func origin(_ src: String) -> Result<Origin, Binder.Refusal> {
            func refused(_ words: String) -> Result<Origin, Binder.Refusal> { .failure(Binder.Refusal(words: words)) }
            let text = src.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, text.utf8.count <= srcLimit, !text.contains(where: \.isNewline) else {
                return refused("src is one line of at most \(srcLimit) characters: a path, an http(s) address or piece:<ref>.")
            }
            if text.hasPrefix("piece:") {
                let parts = text.dropFirst("piece:".count).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                let ref = parts.first ?? ""
                let number = parts.count == 2 ? Int(parts[1]) : nil
                guard !ref.isEmpty, ref.count <= 40, ref.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }),
                      parts.count == 1 || (parts.count == 2 && (number ?? 0) >= 1) else {
                    return refused("it is no piece: piece:<ref> names a Make piece by its ref, piece:<ref>/<n> one version.")
                }
                return .success(.piece(ref, number))
            }
            if text.hasPrefix("/") || text.hasPrefix("~") { return .success(.file(text)) }
            if let url = URL(string: text), let scheme = url.scheme?.lowercased() {
                if scheme == "file" { return url.path.isEmpty ? refused("it names no file.") : .success(.file(url.path)) }
                if scheme == "http" || scheme == "https" {
                    guard url.host?.isEmpty == false else { return refused("it names no host.") }
                    return .success(.remote(url))
                }
                return refused("its scheme is no source I can show; src is a file path, an http(s) address or piece:<ref>.")
            }
            return .success(.file(text))
        }

        public static func medium(of name: String, remote: Bool) -> String {
            let type = (name as NSString).pathExtension
            guard !type.isEmpty, let kind = UTType(filenameExtension: type) else { return remote ? "page" : "document" }
            if kind.conforms(to: .image) { return "still" }
            if kind.conforms(to: .audiovisualContent) { return "motion" }
            return remote ? "page" : "document"
        }

        func bound(_ binder: inout Binder) -> Viewport {
            guard let path = bind?["src"] else { return self }
            var drawn = self
            drawn.src = binder.words("src", path, limit: Self.srcLimit)
            drawn.stale = binder.freshness()
            return drawn
        }

        var sources: [String] { [src, poster].compactMap { $0 } }

        func seeing(_ admitted: [String: Seen], place: String) -> Viewport {
            var drawn = self
            drawn.seen = src.map { admitted[$0] ?? .refusing($0, "it has not been admitted yet") }
            drawn.seen?.place = place
            drawn.posterSeen = poster.map { poster in
                guard let seen = admitted[poster]?.picture else { return .refusing(poster, "it has not been admitted yet") }
                return seen.still || seen.refused != nil ? seen : .refusing(poster, "a poster is a picture")
            }
            return drawn
        }

        public var reading: [String] {
            var line = "View · " + (seen?.said ?? src.map { Binder.excerpt($0) + ", not admitted here" } ?? "no source yet")
            if let caption { line += " · " + caption }
            if let alt { line += " · shows: " + alt }
            if let stale = PartFace.asOf(stale) { line += " (" + stale + ")" }
            let frame = height.map { "\(PartFace.amount($0)) points tall" } ?? "aspect " + PartFace.amount(aspect ?? Self.defaultAspect)
            return [line + " · " + frame + (fit == "cover" ? ", cover" : "")]
        }
    }

    public var sources: Set<String> {
        Set(sections.compactMap(\.block).flatMap { block in
            (block.view?.sources ?? []) + (block.canvas?.flat.filter { $0.kind == "image" }.compactMap(\.src) ?? [])
        })
    }

    public var stills: [Seen] {
        sections.compactMap(\.block).flatMap { block in
            [block.view?.seen, block.view?.posterSeen].compactMap { $0 } + (block.canvas?.flat.compactMap(\.seen) ?? [])
        }.filter(\.still)
    }

    public var liveViews: Int { sections.compactMap(\.block?.view?.seen).filter(\.live).count }

    public var livesRefused: Bool {
        sections.compactMap(\.block?.view?.seen).contains { ($0.medium == "motion" || $0.medium == "page") && $0.refused != nil }
    }

    public func seeing(_ admitted: [String: Seen], page: String, liveElsewhere: Int) -> PartFace {
        guard !sources.isEmpty else { return self }
        var face = self
        var live = 0
        for index in face.sections.indices {
            guard var block = face.sections[index].block else { continue }
            if let view = block.view {
                var drawn = view.seeing(admitted, place: page + "#" + block.key)
                if drawn.seen?.live == true {
                    if live >= Viewport.liveLimit {
                        drawn.seen?.refused = "a pane plays at most \(Viewport.liveLimit) live pages and movies at once"
                    } else if live + liveElsewhere >= Viewport.liveAcross {
                        drawn.seen?.refused = "your panes play at most \(Viewport.liveAcross) live pages and movies at once, and the others hold \(liveElsewhere)"
                    } else { live += 1 }
                }
                block.view = drawn
            }
            if let canvas = block.canvas, canvas.flat.contains(where: { $0.kind == "image" }) { block.canvas = canvas.seeing(admitted) }
            face.sections[index].block = block
        }
        return face
    }
}

extension PartFace.Canvas {
    func seeing(_ admitted: [String: PartFace.Seen]) -> Self {
        func see(_ given: Item) -> Item {
            var item = given
            item.items = given.items?.map(see)
            guard item.kind == "image", let src = item.src else { return item }
            guard let seen = admitted[src]?.picture else { item.seen = .refusing(src, "it has not been admitted yet"); return item }
            item.seen = seen.still || seen.refused != nil ? seen
                : .refusing(src, "a canvas image is a picture; show a movie, page or document in a view block")
            return item
        }
        return Self(width: width, height: height, items: items.map(see), stretch: stretch)
    }
}
