import Foundation
import PersistenceCore
// Blueprint: | `FirstPartyModelDiscovery+DeepSeek.swift` | DeepSeek's live model capabilities, shipped limits for ID-only lists and Flash alias resolution |

extension FirstPartyModelDiscovery {
    static func deepSeekList(_ data: Data) throws -> [StatedModel] {
        let bad = ModelListFailure("DeepSeek's model list was not in the shape this build reads")
        guard let root = try? JSONValue.parse(data).objectValue, let rows = root["data"]?.arrayValue else { throw bad }
        var models: [StatedModel] = []
        var aliases: [StatedModel] = []
        for entry in rows {
            guard let row = entry.objectValue, let name = row["id"]?.nonemptyString else { continue }
            let id = FirstPartyModelCatalog.deepSeekModelID(name)
            guard id.hasPrefix("deepseek-"), id != "deepseek-chat", id != "deepseek-reasoner" else { continue }
            var model = StatedModel(id: id)
            model.name = row["name"]?.nonemptyString
            model.contextLength = row["context_window"]?.exactIntegerValue.flatMap { $0 > 0 ? $0 : nil }
            model.maxOutputTokens = row["max_output_tokens"]?.exactIntegerValue.flatMap { $0 > 0 ? $0 : nil }
            if let modalities = row["input_modalities"]?.arrayValue, modalities.allSatisfy({ $0.stringValue != nil }) {
                model.vision = modalities.contains(.string("image"))
            }
            let effort = row["effort"]?.objectValue
            model.efforts = effort?["supported_levels"]?.arrayValue?.compactMap(\.stringValue)
            model.defaultEffort = effort?["default_level"]?.nonemptyString
            if id == name.lowercased() { models.append(model) }
            else { aliases.append(model) }
        }
        return models + aliases
    }

    static func deepSeekDescriptor(_ stated: StatedModel) -> FirstPartyModelDescriptor {
        let shipped = FirstPartyModelCatalog.shippedDescriptor(for: stated.id, providerID: "deepseek")
        let levels = stated.efforts ?? shipped?.supportedReasoningEfforts ?? []
        var seen: Set<String> = ["none"]
        let enabled = levels.map(DeepSeekTransport.mappedEffort).filter {
            ["low", "high", "max"].contains($0) && seen.insert($0).inserted
        }
        let preferred = DeepSeekTransport.mappedEffort(stated.defaultEffort ?? shipped?.defaultReasoningEffort ?? "default")
        let defaultEffort = preferred == "none" || enabled.contains(preferred) ? preferred : "default"
        return FirstPartyModelDescriptor(
            id: stated.id, name: stated.name ?? shipped?.name ?? stated.id,
            contextLength: stated.contextLength ?? shipped?.contextLength ?? 0,
            supportsVision: stated.vision ?? shipped?.supportsVision ?? false,
            supportsJSONMode: true, defaultReasoningEffort: defaultEffort,
            supportedReasoningEfforts: ["none"] + enabled + (defaultEffort == "default" ? ["default"] : []),
            adaptiveThinking: false, maxOutputTokens: stated.maxOutputTokens ?? shipped?.maxOutputTokens
        )
    }
}
