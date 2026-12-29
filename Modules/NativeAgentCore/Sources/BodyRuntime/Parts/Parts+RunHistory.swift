import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
import PersistenceCore
import MindCore
// Blueprint: | `Parts+RunHistory.swift` | Read complete runs, direct returns with no child calls, and the original choices of attention |

extension Parts {
    struct PastRun: Sendable {
        let detail: ExperienceStore.Detail
        let input: JSONValue
        let returned: JSONValue
        let calls: [JSONValue]
        var isWake = false

        static func read(_ detail: ExperienceStore.Detail) -> PastRun? {
            guard let fields = try? JSONValue.parse(detail.row).objectValue,
                  let input = fields["input"], input.objectValue != nil, let returned = fields["returned"] else { return nil }
            if detail.kind == TurnWeigh.hourKind {
                guard let cares = input.objectValue?["chooseHour"]?.arrayValue,
                      input.objectValue?["notebook"]?.objectValue != nil,
                      returned == .null || cares.contains(where: { $0.objectValue?["id"] == returned }) else { return nil }
                return PastRun(detail: detail, input: input, returned: returned, calls: [])
            }
            guard let calls = fields["calls"]?.arrayValue, calls.allSatisfy(valid),
                  case .bool(let isWake) = fields["is_wake"] ?? .bool(false) else { return nil }
            return PastRun(detail: detail, input: input, returned: returned, calls: calls, isWake: isWake)
        }

        private static func valid(_ entry: JSONValue) -> Bool {
            guard let row = entry.objectValue, let call = row["call"]?.arrayValue, call.count == 4,
                  call[0].stringValue != nil, call[1].stringValue != nil, let args = call[2].stringValue,
                  (try? JSONValue.parse(Data(args.utf8)))?.arrayValue != nil,
                  case .bool? = row["write"], let reply = row["out"]?.stringValue,
                  let answer = try? JSONValue.parse(Data(reply.utf8)) else { return false }
            return call[0] == .string("bindings") ? answer.arrayValue != nil : answer.objectValue != nil
        }

        static func direct(_ row: ExperienceStore.Detail, id: String, since: Date, before: Date) -> PastRun? {
            guard let payload = try? JSONValue.parse(row.row).objectValue?["payload"]?.objectValue,
                  payload["phase"] == .string("end"), payload["status"] == .string("ok"),
                  let received = payload["result"]?.stringValue, !received.localizedCaseInsensitiveContains("[redacted"),
                  let input = directInput(payload, id: id),
                  let reply = try? JSONValue.parse(Data(received.utf8)).objectValue?["result"]?.objectValue,
                  let stamp = reply["ability_run"]?.objectValue, stamp["id"] == .string(id),
                  let date = stamp["at"]?.stringValue.flatMap(NativeTimestampFormat.parseISO8601), date >= since, date < before,
                  reply["status"] == .string("ok"), reply["read_only"] == .bool(true),
                  reply["effects"] == .string("none"), reply["notebook_changed"] == .bool(false),
                  reply["calls"] == .array([]), let returned = reply["returned"] else { return nil }
            return PastRun(detail: row, input: input, returned: returned, calls: [])
        }

        private static func directInput(_ payload: [String: JSONValue], id: String) -> JSONValue? {
            if let called = payload[TurnTraceEvent.calledKey] { return called.objectValue == nil ? nil : called }
            guard let sent = payload["args"]?.stringValue, !sent.localizedCaseInsensitiveContains("[redacted"),
                  let request = try? JSONValue.parse(Data(sent.utf8)).objectValue, request["action"] == .string("authored." + id),
                  let input = request["args"], input.objectValue != nil, request["preview"] != .bool(true) else { return nil }
            return input
        }

        static func weighing(_ recorded: ExperienceStore.Weighing) -> PastRun? {
            let (row, happening, fields) = recorded
            guard var felt = fields["felt"]?.objectValue, felt["notebook"]?.objectValue != nil,
                  let worth = fields["weighed"] ?? fields["worth"],
                  let value = worth.numberValue(coercingStrings: false, finiteOnly: true), value >= 0 else { return nil }
            felt["previous"] = fields["previous"]
            let input = TurnWeigh.weighing(happening, .object(felt))
            if let digest = fields["input_digest"], digest.stringValue != (try? input.serializedSHA256()) { return nil }
            if let said = fields["said"] {
                guard let stated = said.objectValue?["worth"]?.numberValue(coercingStrings: false, finiteOnly: true),
                      max(0, stated) == value else { return nil }
            }
            let returned = fields["said"] ?? .double(value)
            return PastRun(detail: row, input: input, returned: returned, calls: [])
        }
    }

    func recentRuns(_ program: OwnedProgram, createdAt: Date?, functions: Set<String>) async throws -> [PastRun] {
        let store = ExperienceStore.at(root)
        let limit = AbilityStore.replaysKept
        let from = Date().addingTimeInterval(-ExperienceStore.detailHorizon)
        if program.kind == .turn {
            guard let mind = NativeAgentEngine.cognitionRuntime(for: root) else { return [] }
            let epoch = await mind.substrateForIntegration().forgettingEpochs().mind
            var weighed: [PastRun] = [], chosen: [PastRun] = []
            if functions.contains("chooseHour") {
                var query = ExperienceStore.DetailQuery(sources: [Attention.detailSource], kinds: [TurnWeigh.hourKind],
                    from: from, limit: limit, newestFirst: true)
                query.holding["$.epoch"] = try JSONValue.string(String(epoch)).serialize(pretty: false)
                query.byteBudget = 4 << 20
                chosen = try await store.details(query).compactMap(PastRun.read)
            }
            if functions.contains("weigh") {
                weighed = try await store.recentWeighings(epoch: epoch, limit: limit).compactMap(PastRun.weighing)
            }
            var runs: [PastRun] = []
            for index in 0..<max(weighed.count, chosen.count) {
                if weighed.indices.contains(index) { runs.append(weighed[index]) }
                if chosen.indices.contains(index) { runs.append(chosen[index]) }
            }
            return runs
        }
        guard let createdAt else { return [] }
        let since = max(from, createdAt)
        var query = ExperienceStore.DetailQuery(sources: [AbilityStore.runDetailSource], subjects: [program.id],
            kinds: [AbilityStore.replayKind], from: since, limit: limit, newestFirst: true)
        query.byteBudget = 4 << 20
        let rows = try await store.details(query)
        var runs = rows.compactMap(PastRun.read)
        if rows.count < limit {
            let before = rows.map(\.at).min() ?? Date()
            var traces = ExperienceStore.DetailQuery(sources: ["trace"], from: since, through: before, limit: limit * 2, newestFirst: true)
            traces.dispatchAction = "authored." + program.id
            traces.byteBudget = 512 << 10
            let older = try await store.details(traces)
            runs += older.compactMap { PastRun.direct($0, id: program.id, since: since, before: before) }.prefix(limit - runs.count)
        }
        return runs
    }
}
