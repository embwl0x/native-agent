import Foundation
// Blueprint: | `PageFaceKey.swift` | Page addresses, titles and the PartFaceCatalog of claims |

public struct PageTitleFace: FaceValue {
    public let title: String?
    public init(title: String?) { self.title = title }
}

public enum PageFaceKey {
    public static func item(_ page: String, _ item: String) -> FaceKey { .page(page + "/" + item) }
    public static let catalog = FaceKey.page("catalog/own-pages")
    public static func copy(_ key: String) -> FaceKey { .page("copy/" + key) }
    private static let stepsOfTurn = "turn-steps/"
    public static func turnSteps(_ session: String) -> String { stepsOfTurn + session }
    static func turnStepsSession(_ page: String) -> String? {
        page.hasPrefix(stepsOfTurn) ? String(page.dropFirst(stepsOfTurn.count)) : nil
    }
    public static let panes = "pane/"
    public static let shelf = "make"
    public static func pane(_ session: String, _ id: String) -> String { panes + session + "/" + id }
    public static func paneParts(_ page: String) -> (session: String, id: String)? {
        guard page.hasPrefix(panes) else { return nil }
        let rest = page.dropFirst(panes.count)
        guard let cut = rest.lastIndex(of: "/") else { return nil }
        let session = String(rest[..<cut]), id = String(rest[rest.index(after: cut)...])
        return session.isEmpty || id.isEmpty ? nil : (session, id)
    }
    public static func shelved(_ page: String) -> String? {
        paneParts(page).flatMap { $0.session == shelf ? $0.id : nil }
    }
    public static let madeList = "made", madeLinks = "page:desk/made"
    public static func made(_ ref: String, version: Int? = nil) -> String { "made:" + ref + (version.map { "/\($0)" } ?? "") }
    public static func madeLink(_ ref: String, version: Int? = nil) -> String { "page:desk/" + made(ref, version: version) }
    public static func madeRef(_ item: String) -> String? { madeParts(item)?.ref }
    public static func madeVersion(_ item: String) -> Int? { madeParts(item)?.version }
    private static func madeParts(_ item: String) -> (ref: String, version: Int?)? {
        let parts = item.hasPrefix("made:") ? item.dropFirst(5).split(separator: "/", omittingEmptySubsequences: false).map(String.init) : []
        switch parts.count {
        case 1 where !parts[0].isEmpty: return (parts[0], nil)
        case 2 where !parts[0].isEmpty: return Int(parts[1]).map { (parts[0], $0) }
        default: return nil
        }
    }
}

public struct PartFaceCatalog: FaceValue {
    public enum Claim: Sendable, Equatable, Codable {
        case success(String)
        case failure(PartCallError)
    }
    public let claims: [String: Claim]
    public let failure: PartCallError?
    public init(claims: [String: Claim], failure: PartCallError? = nil) { self.claims = claims; self.failure = failure }
}
