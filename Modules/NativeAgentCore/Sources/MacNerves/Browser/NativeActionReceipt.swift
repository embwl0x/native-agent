import Foundation
import PersistenceCore
// Blueprint: | `NativeActionReceipt.swift` | Native action effect and failure receipt |

public struct NativeActionReceipt: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var actionId: String
    public var name: String?
    public var kind: String?
    public var status: String
    public var detail: String?
    public var dryRun: Bool?
    public var approvalId: String?
    public var createdAt: String?
    public var url: String?
    public var textPath: String?
    public var textPreview: String?
    public var textChars: Int64?
    public var linksPath: String?
    public var pngPath: String?
    public var linkCount: Int64?
    public var linksPreview: [BrowserLink]?
    public var sourceReceipt: JSONValue?
    public var screenshotReceipt: JSONValue?
    public init(
        id: String,
        actionId: String,
        name: String? = nil,
        kind: String? = nil,
        status: String,
        dryRun: Bool? = nil,
        approvalId: String? = nil,
        createdAt: String? = nil,
        url: String? = nil,
        textPath: String? = nil,
        textPreview: String? = nil,
        textChars: Int64? = nil,
        linksPath: String? = nil,
        pngPath: String? = nil,
        linkCount: Int64? = nil,
        linksPreview: [BrowserLink]? = nil,
        sourceReceipt: JSONValue? = nil,
        screenshotReceipt: JSONValue? = nil
    ) {
        self.id = id
        self.actionId = actionId
        self.name = name
        self.kind = kind
        self.status = status
        self.dryRun = dryRun
        self.approvalId = approvalId
        self.createdAt = createdAt
        self.url = url
        self.textPath = textPath
        self.textPreview = textPreview
        self.textChars = textChars
        self.linksPath = linksPath
        self.pngPath = pngPath
        self.linkCount = linkCount
        self.linksPreview = linksPreview
        self.sourceReceipt = sourceReceipt
        self.screenshotReceipt = screenshotReceipt
        self.detail = Self.browserFailureDetail(status: status, sourceReceipt: sourceReceipt)
    }

    init(browserRun run: BrowserRun, actionId: String, name: String, kind: String?) {
        self.init(id: run.id, actionId: actionId, name: name, kind: kind, status: run.status, dryRun: run.dryRun,
                  approvalId: run.approvalId, createdAt: run.createdAt, url: run.url,
                  sourceReceipt: run.sourceReceipt, screenshotReceipt: run.screenshotReceipt)
    }

    private static func browserFailureDetail(status: String, sourceReceipt: JSONValue?) -> String? {
        guard status == "failed", case .string(let cause)? = sourceReceipt?.objectValue?["openError"] else { return nil }
        return cause
    }

    public func matchesAction(_ id: String) -> Bool {
        if actionId == id { return true }
        guard id == "browser.navigate", actionId == "browser.open_url", kind == "browser",
              let source = sourceReceipt?.objectValue else { return false }
        return source["url"]?.stringValue != nil || source["openError"]?.stringValue != nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, actionId, name, kind, status, detail, dryRun, approvalId, createdAt, url, textPath, textPreview, textChars
        case linksPath, pngPath, linkCount, linksPreview, sourceReceipt, screenshotReceipt
    }

    private enum ProjectionKeys: String, CodingKey { case transitionId, output }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        actionId = try fields.decode(String.self, forKey: .actionId)
        name = try fields.decodeIfPresent(String.self, forKey: .name)
        kind = try fields.decodeIfPresent(String.self, forKey: .kind)
        status = try fields.decode(String.self, forKey: .status)
        detail = try fields.decodeIfPresent(String.self, forKey: .detail)
        dryRun = try fields.decodeIfPresent(Bool.self, forKey: .dryRun)
        approvalId = try fields.decodeIfPresent(String.self, forKey: .approvalId)
        createdAt = try fields.decodeIfPresent(String.self, forKey: .createdAt)
        url = try fields.decodeIfPresent(String.self, forKey: .url)
        textPath = try fields.decodeIfPresent(String.self, forKey: .textPath)
        textPreview = try fields.decodeIfPresent(String.self, forKey: .textPreview)
        textChars = try fields.decodeIfPresent(Int64.self, forKey: .textChars)
        linksPath = try fields.decodeIfPresent(String.self, forKey: .linksPath)
        pngPath = try fields.decodeIfPresent(String.self, forKey: .pngPath)
        linkCount = try fields.decodeIfPresent(Int64.self, forKey: .linkCount)
        linksPreview = try fields.decodeIfPresent([BrowserLink].self, forKey: .linksPreview)
        sourceReceipt = try fields.decodeIfPresent(JSONValue.self, forKey: .sourceReceipt)
        screenshotReceipt = try fields.decodeIfPresent(JSONValue.self, forKey: .screenshotReceipt)
        if actionId == "browser.open_url", kind == "browser" {
            let projection = try decoder.container(keyedBy: ProjectionKeys.self)
            if projection.contains(.transitionId) {
                let output = try projection.decodeIfPresent(JSONValue.self, forKey: .output)
                if case .object(let source)? = output?.objectValue?["sourceReceipt"] {
                    sourceReceipt = .object(source)
                }
                if !fields.contains(.detail) {
                    detail = Self.browserFailureDetail(status: status, sourceReceipt: sourceReceipt)
                }
            }
        }
    }

    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
