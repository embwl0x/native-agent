import Foundation
import AppKit
// Blueprint: | `SenseCorner.swift` | Corner address, ownership and source identity |

public enum SenseCorner: Hashable, Codable, Sendable {
    case app(bundleID: String)
    case fileKind(String)
    case site(host: String)
    case stream(id: String)
    case need(id: String)

    /// Use prefixed registry keys to distinguish apps from files and other corners.
    public var key: String {
        switch self {
        case .app(let id): "app:\(id)"
        case .fileKind(let ext): "file:\(ext)"
        case .site(let host): "site:\(host)"
        case .stream(let id): "stream:\(id)"
        case .need(let id): "need:\(id)"
        }
    }

    public init?(key: String) {
        guard let colon = key.firstIndex(of: ":") else { return nil }
        let kind = key[..<colon], value = String(key[key.index(after: colon)...])
        guard !value.isEmpty else { return nil }
        switch kind {
        case "app": self = .app(bundleID: value)
        case "file": self = .fileKind(value.lowercased())
        case "site": self = .site(host: value.lowercased())
        case "stream": self = .stream(id: value)
        case "need": self = .need(id: value)
        default: return nil
        }
    }
}


extension SenseCorner {
    public var surfaceName: String {
        switch self {
        case .app(let id):
            if id == "*" { return "Mac apps" }
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                return url.deletingPathExtension().lastPathComponent
            }
            return id
        case .fileKind(let kind): return kind == "*" ? "Files" : ".\(kind) files"
        case .site(let host): return host == "*" ? "Chrome sites" : host
        case .stream(let id):
            switch id {
            case "web": return "Web pages (read_page / web.read)"
            case "browser": return "Visible browser pages"
            case "mac.read": return "Mac documents"
            case "connectors": return "Connected services"
            default: return id
            }
        case .need(let id): return id
        }
    }
}
