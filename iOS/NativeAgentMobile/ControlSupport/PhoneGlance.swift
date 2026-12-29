import Foundation
// Blueprint: | `PhoneGlance.swift` | The one thing for the user now, as the app leaves it for the widget: its kind, since when, where it opens, the pairing it came from and when that Mac was last heard, never the words |

struct PhoneGlance: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case question, promise, result, rest }

    static let widgetKind = "NativeAgentMobile.Glance"
    static let linkScheme = "nativeagent-phone"

    var kind: Kind
    var pairing: String?
    var since: Date?
    var heardAt: Date?
    var link: URL?

    static let voiceLink = PhoneGlance.link("page", id: "chat", pairing: nil, since: nil)

    var destination: URL? {
        kind == .rest ? Self.link("page", id: "inbox", pairing: pairing, since: nil) : link
    }

    static func link(_ place: String, id: String, pairing: String?, since: Date?, message: String? = nil) -> URL? {
        var link = URLComponents()
        link.scheme = linkScheme
        link.host = place
        link.queryItems = [URLQueryItem(name: "id", value: id)]
        if let pairing { link.queryItems?.append(URLQueryItem(name: "pairing", value: pairing)) }
        if let since { link.queryItems?.append(URLQueryItem(name: "since", value: String(since.timeIntervalSince1970))) }
        if let message { link.queryItems?.append(URLQueryItem(name: "message", value: message)) }
        return link.url
    }

    private static var file: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "NativeAgentAppGroupID") as? String else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("glance.json")
    }

    static func kept() -> PhoneGlance? {
        file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(PhoneGlance.self, from: $0) }
    }

    static func keep(_ glance: PhoneGlance?) throws {
        guard let file else { throw CocoaError(.fileNoSuchFile) }
        guard let glance else {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            return
        }
        try JSONEncoder().encode(glance).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
