import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `CognitiveReflectionReceipt+Payload.swift` | Checked reflection receipt payload codec; a receipt saved without a `view` field takes its stance from the `view:` lines its reflection holds |

extension CognitiveReflectionReceipt {
    init?(payload: JSONValue) throws {
        guard let object = payload.objectValue,
              let id = object["id"]?.stringValue.flatMap(UUID.init(uuidString:)),
              let reason = object["reason"]?.stringValue,
              let prompt = object["prompt"]?.stringValue,
              let surface = object["surface"]?.stringValue,
              let model = object["model"]?.stringValue,
              let requestProvider = object["requestProvider"]?.stringValue,
              let reasoningEffort = object["reasoningEffort"]?.stringValue,
              let requestedAt = object["requestedAt"]?.numberValue(coercingStrings: false, finiteOnly: false).map(Date.init(timeIntervalSince1970:)),
              let resultSummary = object["resultSummary"]?.stringValue,
              let provider = object["provider"]?.stringValue,
              let createdAt = object["createdAt"]?.numberValue(coercingStrings: false, finiteOnly: false).map(Date.init(timeIntervalSince1970:)) else {
            return nil
        }
        func read<T: Decodable>(_ key: String, as type: T.Type) throws -> T {
            guard let value = object[key] else { throw CognitiveArtifactCodec.FieldFailure(path: key) }
            do { return try value.decoded(as: type) }
            catch { throw CognitiveArtifactCodec.FieldFailure(path: key + ": " + String(describing: error)) }
        }
        let requestCares: [CognitiveCareLine]
        if object["requestCares"] != nil || object["careIntegrationPending"] == .bool(true) {
            requestCares = try read("requestCares", as: [CognitiveCareLine].self)
        } else { requestCares = [] }
        var judgment = try read("judgment", as: CognitiveReflectionJudgment?.self)
        if var value = judgment {
            guard value.affect.map({ $0.isFinite && (-1...1).contains($0) }) ?? true else {
                throw CognitiveArtifactCodec.FieldFailure(path: "judgment.affect")
            }
            if object["judgment"]?.objectValue?["view"] == nil { value.view = Self.writtenView(in: value) }
            judgment = value
        }
        let request = CognitiveReflectionRequest(
            reason: reason,
            prompt: prompt,
            surface: surface,
            model: model,
            provider: requestProvider,
            reasoningEffort: reasoningEffort,
            requestedAt: requestedAt,
            sourceNodeIds: object["requestSourceNodeIds"]?.arrayValue?.compactMap { $0.stringValue.flatMap(UUID.init(uuidString:)) } ?? [],
            sourcePeerIds: try read("requestSourcePeerIds", as: [String]?.self),
            material: try read("requestMaterial", as: [String: CognitiveReflectionCause].self),
            cares: requestCares
        )
        self.init(
            id: id,
            request: request,
            resultSummary: resultSummary,
            provider: provider,
            createdAt: createdAt,
            cancelled: object["cancelled"]?.boolValue ?? false,
            estimatedPromptTokens: object["estimatedPromptTokens"]?.integerValue.flatMap(Int.init(exactly:)) ?? 0,
            estimatedResultTokens: object["estimatedResultTokens"]?.integerValue.flatMap(Int.init(exactly:)) ?? 0,
            estimatedCostUnits: object["estimatedCostUnits"]?.numberValue(coercingStrings: false, finiteOnly: false) ?? 0,
            affectedCareIDs: object["proposalIds"]?.arrayValue?.compactMap { $0.stringValue.flatMap(UUID.init(uuidString:)) } ?? [],
            judgment: judgment,
            dispositionSaveFailed: object["dispositionSaveFailed"]?.boolValue ?? false,
            careIntegrationPending: object["careIntegrationPending"]?.boolValue,
            integrationEpoch: object["integrationEpoch"]?.integerValue.flatMap(UInt64.init(exactly:)),
            integrationSkipped: object["integrationSkipped"]?.stringValue
        )
        journalPending = object["journalPending"]?.boolValue
    }

    private static func writtenView(in judgment: CognitiveReflectionJudgment) -> CognitiveCare.Stance? {
        guard !judgment.sources.isEmpty else { return nil }
        var parts: [String: String] = [:]
        for raw in judgment.reflection.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: "-*0123456789. )\t")).replacingOccurrences(of: "**", with: "")
            guard let label = ["view:", "because:", "unless:"].first(where: line.lowercased().hasPrefix),
                  label != "view:" || parts[label] == nil else { continue }
            parts[label] = line.dropFirst(label.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let text = parts["view:"], !text.isEmpty else { return nil }
        return .init(text: text, because: parts["because:"] ?? "", wouldChangeMind: parts["unless:"] ?? "")
    }

    func toJSON() -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(id.uuidString),
            "reason": .string(request.reason),
            "prompt": .string(request.prompt),
            "surface": .string(request.surface),
            "model": .string(request.model),
            "requestProvider": .string(request.provider),
            "reasoningEffort": .string(request.reasoningEffort),
            "requestedAt": .double(request.requestedAt.timeIntervalSince1970),
            "requestSourceNodeIds": .array(request.sourceNodeIds.map { .string($0.uuidString) }),
            "requestSourcePeerIds": request.sourcePeerIds.map { .array($0.map { .string($0) }) } ?? .null,
            "requestMaterial": .object(request.material.mapValues { cause in .object([
                "text": .string(cause.text),
                "sourcePeerIds": cause.sourcePeerIds.map { .array($0.map(JSONValue.string)) } ?? .null,
                "sourceNodeIds": .array(cause.sourceNodeIds.map { .string($0.uuidString) }),
                "sourceRefs": .array(cause.sourceRefs.map(JSONValue.string)),
            ]) }),
            "judgment": judgment.map { value in .object([
                "reflection": .string(value.reflection),
                "affect": value.affect.map { .double($0) } ?? .null,
                "view": value.view.map { .object([
                    "text": .string($0.text), "because": .string($0.because), "wouldChangeMind": .string($0.wouldChangeMind),
                ]) } ?? .null,
                "takeaway": value.takeaway.map { .string($0) } ?? .null,
                "question": value.question.map { .string($0) } ?? .null,
                "sources": .array(value.sources.map { .string($0) }),
                "care": value.care.map { .string($0) } ?? .null,
            ]) } ?? .null,
            "resultSummary": .string(resultSummary),
            "provider": .string(provider),
            "createdAt": .double(createdAt.timeIntervalSince1970),
            "cancelled": .bool(cancelled),
            "dispositionSaveFailed": .bool(dispositionSaveFailed),
            "estimatedPromptTokens": .int(Int64(estimatedPromptTokens)),
            "estimatedResultTokens": .int(Int64(estimatedResultTokens)),
            "estimatedCostUnits": .double(estimatedCostUnits),
            "proposalIds": .array(affectedCareIDs.map { .string($0.uuidString) }),
        ]
        object["requestCares"] = .array(request.cares.map { .object([
            "key": .string($0.key), "id": .string($0.id.uuidString), "text": .string($0.text)]) })
        if let journalPending { object["journalPending"] = .bool(journalPending) }
        if let careIntegrationPending { object["careIntegrationPending"] = .bool(careIntegrationPending) }
        if let integrationEpoch { object["integrationEpoch"] = .int(Int64(integrationEpoch)) }
        if let integrationSkipped { object["integrationSkipped"] = .string(integrationSkipped) }
        return .object(object)
    }
}
