import CoreGraphics
import Foundation
import UniformTypeIdentifiers
// Blueprint: | `ThingShape.swift` | `ThingShape`: what a file is to somebody looking at it (a picture, a movie, a document, a page, a 3D model, a sound by its wave), its own shape and a movie's or a sound's length, measured once, so its place is known before it is drawn, apart from the version on the attachment; a file nobody can look at has none, and a sound goes to the phone without a shape |

public struct ThingShape: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case picture, movie, document, page, model, sound

        public init?(type: String) {
            let type = type.lowercased()
            if Self.movies.contains(type) { self = .movie }
            else if SolidScene.types.contains(type) { self = .model }
            else if Self.pages.contains(type) { self = .page }
            else if let known = UTType(filenameExtension: type), !known.isDynamic {
                if known.conforms(to: .image) { self = .picture }
                else if known.conforms(to: .audio) { self = .sound }
                else if [.pdf, .rtf, .rtfd, .presentation, .spreadsheet, .compositeContent].contains(where: known.conforms(to:)) { self = .document }
                else { return nil }
            } else { return nil }
        }

        private static let movies: Set = ["mp4", "mov", "m4v", BoardDocument.reelType]
        private static let pages: Set = ["html", "htm", "xhtml"]
    }

    public let kind: Kind
    public let width: Double
    public let height: Double
    public let seconds: Double?

    public init?(_ kind: Kind, _ size: CGSize, seconds: Double? = nil) {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        self.kind = kind
        (width, height) = (size.width, size.height)
        self.seconds = seconds
    }

    public var size: CGSize { CGSize(width: width, height: height) }

    public static func runs(type: String) -> Bool { type.lowercased() != Reel.type && [.movie, .sound].contains(Kind(type: type)) }

    public var onPhone: ThingShape? { kind == .sound ? nil : self }

    public func fitted(_ side: CGFloat, within room: CGFloat = .infinity) -> CGSize {
        let scale = min(side / max(width, height), room / width)
        return CGSize(width: width * scale, height: height * scale)
    }
}
