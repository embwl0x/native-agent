import Synchronization
import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import os
// Blueprint: | `LLMProviderStatusFeed.swift` | checked, credential-bound observation |

public enum LLMProviderStatusFeed {
    public static let relativePath = "llm/provider_status.json"
    private static let schema = "llm.provider_status.v3"
    public static let staleAfter: TimeInterval = 30 * 24 * 60 * 60
    public static let allowedClockSkew: TimeInterval = 5 * 60

    public enum Status: String, Sendable, Equatable {
        case ok
        case unavailable
        case error
    }

    public struct Record: Sendable, Equatable {
        public let status: Status
        public let checkedAt: Date
        public let detail: String
        public let providerID: String?
        public let model: String?
        public let tested: Bool
        public var cause: String? = nil
        public var credential: String? = nil
        var savedStatus: String? = nil
        var savedDetail: String? = nil
    }

    public enum Reading: Sendable, Equatable {
        case current(Record)
        case stale(Record)
        case unavailable(String)
        case failed(String)
    }

    public static func path(in dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent(relativePath)
    }

    public static func record(for result: NativeAgentShared.ProviderTestResult, checkedAt: Date = Date()) -> Record {
        let verdict = result.verdict
        let status: Status = switch verdict {
        case .passed: .ok
        case .unsupported, .unrecognized: .unavailable
        case .missingCredential, .failed: .error
        }
        let fallbackDetail: String
        switch status {
        case .ok: fallbackDetail = "Provider reachability check passed."
        case .unavailable:
            fallbackDetail = verdict == .unsupported ? "No native reachability probe is available for this provider."
                : "The reachability check returned an unrecognized result."
        case .error: fallbackDetail = "Provider reachability check failed."
        }
        return Record(
            status: status,
            checkedAt: checkedAt,
            detail: bounded(result.error ?? result.detail, maximum: 240) ?? fallbackDetail,
            providerID: bounded(result.provider_id, maximum: 120),
            model: bounded(result.model_used, maximum: 160),
            tested: verdict.tested,
            cause: result.cause
        )
    }

    public static func write(
        _ result: NativeAgentShared.ProviderTestResult,
        dataRoot: URL,
        checkedAt: Date = Date()
    ) async throws {
        try await write(record(for: result, checkedAt: checkedAt), to: path(in: dataRoot), credential: result.credential)
    }

    public enum Answer: Sendable {
        case answered
        case rejected(String)
    }

    static let answerProofInterval: TimeInterval = 60 * 60

    public static func recordAnswer(_ answer: Answer, providerID: String, model: String, credential: String, dataRoot: URL,
                                    answeredAt: Date = Date()) async {
        let saved = receipts(dataRoot: dataRoot)
        guard saved.unreadable == nil else { return }
        let verdict = saved.verdict(providerID: providerID, credential: credential)
        let result: NativeAgentShared.ProviderTestResult
        switch answer {
        case .answered:
            if case .proven(let checkedAt) = verdict, answeredAt.timeIntervalSince(checkedAt) < answerProofInterval { return }
            result = .init(provider_id: providerID, verdict: .passed, model_used: model,
                           detail: "A model call was answered.", credential: credential)
        case .rejected(let why):
            if verdict == .rejected { return }
            result = .init(provider_id: providerID, verdict: .failed, model_used: model,
                           error: why, cause: ProviderFailure.authExpired.encoded, credential: credential)
        }
        do {
            try await write(result, dataRoot: dataRoot, checkedAt: answeredAt)
        } catch {
            nativeLog("provider_status: %@'s answered call left no receipt: %@", providerID, ProviderFailure.diagnosticDescription(error))
        }
    }

    public static func credentialFingerprint(providerID: String, dataRoot: URL) throws -> String? {
        let account = try credential(providerID: providerID, dataRoot: dataRoot)
        return account.credential.isEmpty ? nil : account.credential
    }

    static func credential(providerID: String, dataRoot: URL) throws -> ProviderHold.Account {
        switch ProviderRouter.connectionProbe(providerID, authMode: nil) {
        case .oauth, .unsupported:
            return try ProviderRouter.signedInCredential(providerID: providerID, dataRoot: dataRoot)
        case .apiKey:
            let key = try LLMCredentialResolver.checkedAPIKey(providerConfigFile: "\(providerID).json", dataRoot: dataRoot)
            return ProviderHold.Account(token: key)
        }
    }

    public static func fingerprint(_ key: String) -> String {
        SHA256Hex.of(utf8: key, prefixBytes: 8)
    }

    public struct Receipts: Sendable {
        let rows: [String: [String: Reading]]
        var diagnostic: Reading? = nil
        public let unreadable: String?

        public enum Verdict: Equatable, Sendable {
            case unchecked
            case proven(Date)
            case rejected
            case failed(String)
        }

        func reading(providerID: String, credential: String) -> Reading? {
            let checks = rows[providerID]
            if !credential.isEmpty, let match = checks?[credential] { return match }
            if case .failed(let why)? = checks?[""] { return .failed(why) }
            return nil
        }

        public func verdict(providerID: String, credential: String) -> Verdict {
            let own = reading(providerID: providerID, credential: credential)
            if case .failed(let why)? = own { return .failed(why) }
            guard case .current(let record)? = own, record.tested else { return .unchecked }
            guard record.checkedAt.timeIntervalSinceNow <= allowedClockSkew else {
                return .failed("Provider check timestamp is too far in the future.")
            }
            switch record.savedStatus {
            case "ok"?:
                return Date().timeIntervalSince(record.checkedAt) > staleAfter ? .unchecked : .proven(record.checkedAt)
            case "error"?:
                let cause = record.cause.flatMap(ProviderFailure.decoded)
                if cause == .authExpired { return .rejected }
                return .failed(record.savedDetail ?? "the check failed")
            default: return .unchecked
            }
        }
    }

    private static let receiptGeneration = Mutex<(
        path: URL, bytes: Data, receipts: Receipts
    )?>(nil)

    public static func receipts(dataRoot: URL) -> Receipts {
        let url = path(in: dataRoot)
        let data: Data
        do {
            guard let present = try ProviderStateValidation.dataIfPresent(at: url) else {
                return Receipts(rows: [:], diagnostic: .unavailable("Provider status has not been written yet."), unreadable: nil)
            }
            data = present
        } catch {
            let why = "Provider status file \(url.path): \(error.localizedDescription)"
            return Receipts(rows: [:], diagnostic: .failed(why), unreadable: why)
        }
        return receiptGeneration.withLock { generation in
            if let generation, generation.path == url, generation.bytes == data { return generation.receipts }
            do {
                let envelope = try envelope(data, at: url)
                var rows: [String: [String: Reading]] = [:]
                for (id, value) in envelope {
                    guard let checks = value.objectValue else {
                        rows[id] = ["": .failed(invalid(url, "has invalid checks for \(id)").localizedDescription)]
                        continue
                    }
                    for (binding, check) in checks {
                        do {
                            let record = try decode(check, at: url, providerID: id, credential: binding.isEmpty ? nil : binding)
                            rows[id, default: [:]][binding] = .current(record)
                        } catch {
                            rows[id, default: [:]][binding] = .failed(error.localizedDescription)
                        }
                    }
                }
                let receipts = Receipts(rows: rows, unreadable: nil)
                generation = (url, data, receipts)
                return receipts
            } catch {
                let why = error.localizedDescription
                return Receipts(rows: [:], diagnostic: .failed(why), unreadable: why)
            }
        }
    }

    private static func envelope(_ data: Data, at url: URL) throws -> [String: JSONValue] {
        guard case .object(let file) = try JSONValue.parse(data),
              case .object(let rows)? = file["byProvider"] else {
            throw invalid(url, "requires a provider status schema and a byProvider object")
        }
        switch file["schema"] {
        case .string(let version)? where version == schema: return rows
        case .string("llm.provider_status.v2")?:
            return rows.mapValues { old in
                guard var row = old.objectValue, let credential = row["credential"]?.stringValue, !credential.isEmpty else {
                    return .object(["": old])
                }
                row.removeValue(forKey: "credential")
                return .object([credential: .object(row)])
            }
        default: throw invalid(url, "has an unsupported provider status schema")
        }
    }

    private static func invalid(_ url: URL, _ why: String) -> ProviderRoutingError {
        .underlying("Provider status at \(url.path) \(why); repair the saved checks before replacing them.")
    }

    private static func decode(_ value: JSONValue, at url: URL, providerID: String?, credential: String?) throws -> Record {
        let location = providerID.map { "row \($0)" } ?? "latest check"
        guard case .object(let row) = value,
              case .string(let raw)? = row["status"], let status = Status(rawValue: raw),
              case .string(let checked)? = row["checkedAt"],
              let date = NativeTimestampFormat.parseISO8601FractionalFirst(checked),
              case .string(let detail)? = row["detail"], !detail.isEmpty,
              case .bool(let tested)? = row["tested"] else {
            throw invalid(url, "has an invalid \(location) (status, checkedAt, detail or tested)")
        }
        func optionalString(_ key: String, nullable: Bool = false) throws -> String? {
            guard let value = row[key] else { return nil }
            if nullable && value == .null { return nil }
            guard case .string(let text) = value, !text.isEmpty else {
                throw invalid(url, "has an invalid \(location).\(key)")
            }
            return text
        }
        let id = try optionalString("providerId", nullable: true)
        if let providerID, providerID.isEmpty || id != providerID {
            throw invalid(url, "has a mismatched \(location).providerId")
        }
        guard row["credential"] == nil else { throw invalid(url, "has an invalid \(location).credential") }
        return Record(status: status, checkedAt: date, detail: String(detail.prefix(240)),
            providerID: id, model: try optionalString("model", nullable: true), tested: tested,
            cause: try optionalString("cause"), credential: credential,
            savedStatus: raw, savedDetail: detail)
    }

    public static func write(_ record: Record, to url: URL, credential: String? = nil) async throws {
        try await DurableFiles.withFileLock(url) {
            var object: [String: JSONValue] = [
                "status": .string(record.status.rawValue),
                "checkedAt": .string(NativeTimestampFormat.fractionalZulu(record.checkedAt)),
                "detail": .string(bounded(record.detail, maximum: 240) ?? "Provider check produced no detail."),
                "providerId": record.providerID.map { .string($0) } ?? .null,
                "model": record.model.map { .string($0) } ?? .null,
                "tested": .bool(record.tested),
            ]
            if let cause = record.cause { object["cause"] = .string(cause) }
            guard credential != "" else { throw invalid(url, "has an empty credential fingerprint") }
            var byProvider: [String: JSONValue] = [:]
            if let data = try ProviderStateValidation.dataIfPresent(at: url) {
                byProvider = try envelope(data, at: url)
            }
            let row = JSONValue.object(object)
            let parsed = try decode(row, at: url, providerID: record.providerID, credential: credential)
            if let id = record.providerID {
                let binding = credential ?? ""
                guard var checks = (byProvider[id] ?? .object([:])).objectValue else {
                    throw invalid(url, "has invalid checks for \(id)")
                }
                if let saved = checks[binding]?.objectValue, saved["tested"] == .bool(true) {
                    if !record.tested { return }
                    if credential != nil, case .string(let savedAt)? = saved["checkedAt"],
                       let savedDate = NativeTimestampFormat.parseISO8601FractionalFirst(savedAt),
                       savedDate <= Date().addingTimeInterval(allowedClockSkew) {
                        if savedDate > parsed.checkedAt { return }
                        if savedDate == parsed.checkedAt, saved["status"] == .string(Status.error.rawValue) {
                            if parsed.status == .ok { return }
                            if parsed.status == .error, let cause = saved["cause"]?.stringValue, ProviderFailure.decoded(cause) == .authExpired,
                               parsed.cause.flatMap(ProviderFailure.decoded) != .authExpired { return }
                        }
                    }
                }
                checks[binding] = row
                byProvider[id] = .object(checks)
            }
            try await DurableFiles.writeJSON(.object(["schema": .string(schema), "byProvider": .object(byProvider)]), to: url)
        }
    }

    public static func read(providerID: String, dataRoot: URL, now: Date = Date()) -> Reading {
        let url = path(in: dataRoot)
        let saved = receipts(dataRoot: dataRoot)
        if let diagnostic = saved.diagnostic { return diagnostic }
        guard let checks = saved.rows[providerID], !checks.isEmpty else {
            return .unavailable("The active provider has no saved connection check.")
        }
        if checks.count == 1, let unbound = checks[""] {
            if case .failed = unbound { return unbound }
            return .unavailable("The active provider has no credential-bound connection check.")
        }
        let own: Reading
        do {
            guard let credential = try credentialFingerprint(providerID: providerID, dataRoot: dataRoot) else {
                return .unavailable("The active provider has no current credential.")
            }
            guard let reading = saved.reading(providerID: providerID, credential: credential) else {
                return .unavailable("The active provider has no saved connection check for its current credential.")
            }
            own = reading
        } catch {
            return .failed(ProviderFailure.diagnosticDescription(error))
        }
        guard case .current(let record) = own else { return own }
        if record.checkedAt.timeIntervalSince(now) > allowedClockSkew {
            return .failed("Provider status file \(url.path) has a check timestamp too far in the future.")
        }
        switch record.status {
        case .error:
            return .failed(record.detail)
        case .unavailable:
            return .unavailable(record.detail)
        case .ok:
            return now.timeIntervalSince(record.checkedAt) > staleAfter
                ? .stale(record)
                : .current(record)
        }
    }

    private static func bounded(_ value: String?, maximum: Int) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(max(0, maximum)))
    }
}
