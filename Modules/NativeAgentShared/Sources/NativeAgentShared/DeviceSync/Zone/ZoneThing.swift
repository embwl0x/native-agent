import CryptoKit
import Foundation
// Blueprint: | `ZoneThing.swift` | One thing in the conversation's iCloud zone: its name for life, what it is and whose hand holds the pen |

public struct ZoneThing: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case message = "zone.message"
        case conversation = "zone.conversation"
        case order = "zone.order"
        case device = "zone.device"
        case file = "zone.file"
        case letter = "zone.letter"
        case now = "zone.now"
        case page = "zone.page"
    }

    public enum Pen: String, Sendable {
        case user = "zone-user"
        case agent = "zone-mac"
    }

    public let name: String
    public let kind: Kind
    public var pen: Pen
    public var session: String?
    public var body: String
    public var sealedBody: String?
    public var at: Date
    public var seal: String
    public var file: URL?
    public var saved: ZoneSaved?

    public init(name: String, kind: Kind, pen: Pen, session: String? = nil, body: String, at: Date = Date(),
                seal: String = "", file: URL? = nil, saved: ZoneSaved? = nil) {
        self.name = name
        self.kind = kind
        self.pen = pen
        self.session = session
        self.body = body
        self.at = at
        self.seal = seal
        self.file = file
        self.saved = saved
    }

    public init<Body: Encodable>(name: String, kind: Kind, pen: Pen, session: String? = nil, _ body: Body, at: Date = Date(),
                                 saved: ZoneSaved? = nil) throws {
        self.init(name: name, kind: kind, pen: pen, session: session, body: try Self.text(body), at: at, saved: saved)
    }

    private var sealedWords: Data {
        Data([name, kind.rawValue, pen.rawValue, session ?? "", sealedBody ?? SHA256Hex.of(utf8: body)].joined(separator: "\n").utf8)
    }

    public func sealed(with secret: Data) -> ZoneThing {
        var copy = self
        copy.sealedBody = nil
        copy.seal = Data(HMAC<SHA256>.authenticationCode(for: copy.sealedWords, using: SymmetricKey(data: secret))).base64EncodedString()
        return copy
    }

    public func isSealed(with secret: Data) -> Bool {
        guard secret.count == 32, let code = Data(base64Encoded: seal) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(code, authenticating: sealedWords, using: SymmetricKey(data: secret))
    }

    public static func text<Body: Encodable>(_ body: Body) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(body), as: UTF8.self)
    }
}

public struct ZoneSaved: Sendable, Equatable {
    public let system: Data
    public let at: Date?

    public init(system: Data, at: Date?) {
        self.system = system
        self.at = at
    }
}
