import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartTrial+Inputs.swift` | The same work across two retained versions, by public contract and input. Paths describe what ran. Each input owns its measured turns, including older turns only when all the version's runs identify that input |

extension PartTrial {
    struct Work: Hashable, Sendable {
        let part: String
        let verb: String
        let digest: String
        let contract: JSONValue

        init?(_ file: AbilityStore.File, _ operation: [String: JSONValue], digest: String) {
            part = file.id
            self.digest = digest
            if let answers = file.metadata["answers"]?.objectValue, !answers.isEmpty {
                let preview = operation["input_preview"]?.stringValue
                guard let name = operation["verb"]?.stringValue ?? preview.flatMap({ try? JSONValue.parse(Data($0.utf8)).objectValue?["verb"]?.stringValue }),
                      var answer = answers[name]?.objectValue else { return nil }
                verb = name
                answer.removeValue(forKey: "description")
                answer.removeValue(forKey: "summary")
                answer["args"] = answer["args"].map(AbilityStore.contractSchema)
                contract = .object(answer)
            } else {
                guard let schema = file.metadata["candidate"]?.objectValue?["program"]?.objectValue?["schema"] else { return nil }
                verb = file.metadata["face"]?.objectValue?["action"]?.stringValue ?? "authored." + file.id
                contract = AbilityStore.contractSchema(schema)
            }
        }
    }

    struct Sample: Sendable, Equatable {
        var total = 0
        var completed = 0
        var refused = 0
        var faults = 0
        var asked = 0
        var paths = Set<String>()
        var first: Date?
        var run = 0
        var result = ""
        var rounds: [Int: Int] = [:]

        var measured: Tally { Tally(uses: total, targetMisses: faults, surprises: faults, rounds: rounds) }
        var clean: Bool { completed > 0 && completed == total }
        var stopped: Bool { refused > 0 || faults > 0 }
        var stops: [String] {
            var words: [String] = []
            if refused > 0 { words.append("\(refused) refused") }
            if faults > 0 { words.append(faults == 1 ? "1 fault" : "\(faults) faults") }
            return words
        }
        var counts: String {
            var words = stops
            if completed > 0 { words.insert("\(completed) completed", at: 0) }
            if total > completed + refused + faults { words.append("\(total - completed - refused - faults) other") }
            return words.joined(separator: ", ")
        }

        static func read(_ fields: [String: JSONValue], file: AbilityStore.File, rounds: [Int: Int]) throws -> [Work: Sample] {
            guard let count = fields["count"]?.exactIntegerValue, count > 0 else { return [:] }
            var grouped: [Work: Sample] = [:], remaining = count
            for (path, value) in fields["operations"]?.objectValue ?? [:] {
                guard let operation = value.objectValue, let scope = operation["scope"],
                      let calls = scope.objectValue?["calls"]?.arrayValue,
                      let digest = scope.objectValue?["input_digest"]?.nonblankString,
                      try scope.serializedSHA256() == path, let work = Work(file, operation, digest: digest),
                      let run = operation["last_run"]?.exactIntegerValue, (1...count).contains(run),
                      let result = operation["last"]?.stringValue, AbilityStore.operationOutcomes.contains(result),
                      (operation[result]?.exactIntegerValue ?? 0) > 0 else { continue }
                let total = Int(try AbilityStore.outcomeCount(operation, at: path, names: AbilityStore.operationOutcomes))
                let completed = operation["completed"]?.exactIntegerValue ?? 0
                guard total <= remaining, completed == 0 || AbilityStore.ranClean(calls),
                      let asked = (operation["asked_judgment"] ?? .int(0)).exactIntegerValue, (0...total).contains(asked) else { return [:] }
                remaining -= total
                var sample = grouped[work] ?? Sample()
                sample.total += total
                sample.completed += completed
                sample.refused += operation["refused"]?.exactIntegerValue ?? 0
                sample.faults += Int(try AbilityStore.outcomeCount(operation, at: path, names: ["error", "cut"]))
                sample.asked += asked
                sample.paths.insert(path)
                if run > sample.run { sample.run = run; sample.result = result }
                let first = (operation["first_seen"] ?? operation["at"])?.stringValue.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst)
                if let first { sample.first = min(first, sample.first ?? first) }
                grouped[work] = sample
            }
            for (work, sample) in grouped {
                let saved = fields["input_rounds"]?.objectValue?[work.digest]
                let histogram = sample.total == count ? rounds : try AbilityStore.roundHistogram(saved, at: work.digest, uses: Int64(count))
                var left = sample.total
                for (round, turns) in histogram {
                    guard round > 0, turns <= left / round else { left = -1; break }
                    left -= turns * round
                }
                if left >= 0 { grouped[work]?.rounds = histogram }
            }
            return grouped
        }
    }

    package struct Match: Sendable {
        let work: Work
        let before: Sample
        let now: Sample

        package var first: Date? { now.first }
        package var stopped: Bool { before.stopped }
        package var line: String {
            let verb = work.verb == "authored." + work.part ? "" : " " + work.verb
            return "\(work.part)\(verb) [\(work.digest.prefix(8))] \(before.counts) → \(now.counts) (last \(now.result)). Cause unknown."
        }

        package var brief: String {
            let prior = before.stops.joined(separator: ", ")
            return "\(work.part) same input [\(work.digest.prefix(8))] \(prior) → \(now.result). Cause unknown."
        }

        func show(in operations: inout [String: JSONValue]) {
            for path in now.paths {
                guard var row = operations[path]?.objectValue else { continue }
                guard row["last_run"]?.exactIntegerValue == now.run else { continue }
                var summary = "\(before.counts) → \(now.counts)"
                if before.paths != now.paths { summary += ", path changed" }
                if let mean = now.measured.meanRounds, let prior = before.measured.meanRounds {
                    unsafe summary += String(format: ", %.2f → %.2f rounds/turn", prior, mean)
                }
                row["same_input"] = .string(summary)
                operations[path] = .object(row)
                return
            }
        }
    }

    package static func reading(_ learned: JSONValue?, trial: Tally, kept: Tally) -> JSONValue? {
        guard var reading = learned?.objectValue, var use = reading["use"]?.objectValue,
              let operations = use["operations"]?.objectValue else { return learned }
        var paths = operations.mapValues { value -> JSONValue in
            guard var row = value.objectValue else { return value }
            row.removeValue(forKey: "first_seen")
            return .object(row)
        }
        for match in matches(trial: trial, kept: kept) { match.show(in: &paths) }
        var length = 8
        while Set(paths.keys.map { $0.prefix(length) }).count < paths.count { length += 1 }
        use["operations"] = .object(Dictionary(uniqueKeysWithValues: paths.map { (String($0.key.prefix(length)), $0.value) }))
        use.removeValue(forKey: "version")
        reading["use"] = .object(use)
        return .object(reading)
    }

    package static func matches(trial: Tally, kept: Tally) -> [Match] {
        trial.inputs.compactMap { work, now in
            kept.inputs[work].map { Match(work: work, before: $0, now: now) }
        }.sorted { $0.now.run > $1.now.run }
    }
}
