import Foundation
// Blueprint: | `ChatComposerModelGroup.swift` | Account model choices, vendor sections, picture support and listed rates |

public struct ChatComposerModelGroup: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let provider: String
    public let models: [ModelCatalogItem]
    public let vendorGroups: [ChatComposerModelGroup]?

    public init(id: String, provider: String, models: [ModelCatalogItem], vendorGroups: [ChatComposerModelGroup]? = nil) {
        self.id = id
        self.provider = provider
        self.models = models
        self.vendorGroups = vendorGroups
    }

    private static let knownVendorNames = [
        "openai": "OpenAI", "anthropic": "Anthropic", "google": "Google", "x-ai": "xAI",
        "meta-llama": "Meta", "mistralai": "Mistral", "qwen": "Qwen", "deepseek": "DeepSeek",
        "z-ai": "Z.ai", "nvidia": "NVIDIA", "moonshotai": "Moonshot", "microsoft": "Microsoft",
        "amazon": "Amazon", "cohere": "Cohere", "perplexity": "Perplexity", "minimax": "MiniMax",
    ]

    public static func vendorName(_ id: String) -> String {
        if let known = knownVendorNames[id] { return known }
        return id.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    public static func splitsByVendor(_ modelIDs: [String]) -> Bool {
        modelIDs.count > 40 && modelIDs.allSatisfy { $0.contains("/") }
    }

    public static func menuPath(account: String, modelID: String, name: String, splitByVendor: Bool) -> [String] {
        splitByVendor ? [account, vendorName(String(modelID.prefix { $0 != "/" })), name] : [account, name]
    }
}

public extension ProviderModelInfo {
    var menuName: String {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return (label.isEmpty ? id : label) + (supports_vision ? "" : " · Text only")
    }

    var listedRates: String? {
        guard let input = cost_per_1k_in, let output = cost_per_1k_out,
              input.isFinite, output.isFinite, input >= 0, output >= 0 else { return nil }
        func rate(_ price: Double) -> String { (price * 1000).formatted(.number.precision(.significantDigits(1...6))) }
        return "Listed credits per million tokens · \(rate(input)) in · \(rate(output)) out"
    }
}

public extension ProviderInfo {
    func modelOptions(groupByAccount: Bool) -> [PartFace.Control.Option] {
        let offered = offeredModels
        let split = ChatComposerModelGroup.splitsByVendor(offered.map(\.id))
        return offered.map { row in
            let label = shownName + " · " + row.menuName
            let path = ChatComposerModelGroup.menuPath(account: shownName, modelID: row.id, name: row.menuName, splitByVendor: split)
            return .init(id: provider_id + "::" + row.id, label: label, path: groupByAccount || split ? path : nil)
        }
    }
}
