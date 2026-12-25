import CryptoKit
import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `Parts+OwnTurn.swift` | The agent's turn is the app's turn with what the agent wrote over it, kept below one line of turn.js; at launch both it and an open trial's kept version go onto the app's new turn |

extension Parts {
    enum OwnTurn {
        static let line = "// Yours. Above is the app's turn, new with each update. A function here replaces the app's, which you call as app_<name>."

        static func split(_ body: String) -> (app: String, own: String?) {
            guard let at = body.range(of: line) else { return (body, nil) }
            return (String(body[..<at.lowerBound]), String(body[at.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines))
        }

        static func own(in source: String, beside file: AbilityStore.File, app: String, runner: OwnedProgramRunner) async throws -> String {
            func statements(_ text: String) async throws -> [String] {
                try await runner.analyze(text).statements.map {
                    (text as NSString).substring(with: NSRange(location: $0.span[0], length: $0.span[1] - $0.span[0]))
                }
            }
            let given = split(source), held = split(file.body)
            let follows = held.own != nil || AbilityStore.isSeed(file)
            if given.app.utf8.elementsEqual(app.utf8) || (follows && given.app.utf8.elementsEqual(held.app.utf8)) {
                return given.own ?? ""
            }
            var apps = Set(try await statements(app))
            if follows { apps.formUnion(try await statements(held.app)) }
            return (try await statements(given.app).filter { !apps.contains($0) } + [given.own ?? ""])
                .filter { !$0.isEmpty }.joined(separator: "\n\n")
        }

        static func over(_ app: String, own: String, runner: OwnedProgramRunner) async throws -> (body: String, yours: [String], replaced: [String]) {
            guard !own.isEmpty else { return (app, [], []) }
            func write(_ text: String, over span: [Int], in body: NSMutableString) {
                body.replaceCharacters(in: NSRange(location: span[0], length: span[1] - span[0]), with: text)
            }
            let mine = try await runner.analyze(own).statements
            var yours: [String] = [], replaced: [String] = []
            for name in mine.flatMap(\.names) where !yours.contains(name) { yours.append(name) }
            let below = NSMutableString(string: own), above = NSMutableString(string: app)
            for rebind in mine.compactMap(\.rebind).reversed() { write(rebind.text, over: rebind.span, in: below) }
            for statement in try await runner.analyze(app).statements.reversed() {
                guard let at = statement.callable, let name = statement.names.first, yours.contains(name) else { continue }
                write("app_" + name, over: at, in: above)
                replaced.insert(name, at: 0)
            }
            return ((above as String).trimmingCharacters(in: .newlines) + "\n\n" + line + "\n" + (below as String) + "\n", yours, replaced)
        }
    }

    struct TurnText: Sendable {
        let file: AbilityStore.File
        let analysis: OwnedProgram.Analysis
        let yours: [String]
        let replaced: [String]
    }

    func turnText(_ source: String, beside current: AbilityStore.File, over seed: AbilityStore.File, key: SymmetricKey) async throws -> TurnText {
        let runner = OwnedProgramRunner(dataRoot: root)
        let own = try await OwnTurn.own(in: source, beside: current, app: seed.body, runner: runner)
        let text = try await OwnTurn.over(seed.body, own: own, runner: runner)
        let analysis = try await runner.analyze(text.body)
        var file = seed
        if own.isEmpty {
            guard case .int(let version)? = seed.metadata["version"] else { throw CocoaError(.fileReadCorruptFile) }
            file = try store.bundledSeed(OwnedProgramStore.turnCandidate(seed, analysis: analysis), version: version, key: key)
        } else {
            file.body = text.body
            file.metadata["record"] = .object(seed.record)
            try store.sealTurn(&file, analysis: analysis, key: key)
        }
        return TurnText(file: file, analysis: analysis, yours: text.yours, replaced: text.replaced)
    }

    package struct CarriedTurn: Sendable {
        package let from: String?
        package let to: String
        package let yours: [String]
        package let replaced: [String]
    }

    package func carryTurn(onto seed: AbilityStore.File) async throws -> CarriedTurn? {
        let signer = ManifestSigner(dataRoot: root)
        let current = try abilities.read(id: Self.turnID, slot: .current), previous = try abilities.read(id: Self.turnID, slot: .previous)
        if let current, AbilityStore.isSeed(current) {
            guard let key = try signer.existingSigningKey() else {
                throw ManifestSigningError.keyUnavailable("Installed seed authority is missing")
            }
            _ = try store.proof(current, key: key)
        }
        let key = try await signer.loadOrCreateSigningKey()
        let next = try await turnText(current?.body ?? seed.body, beside: current ?? seed, over: seed, key: key)
        if let current {
            let same = AbilityStore.isSeed(next.file) ? try abilities.isCurrentSeed(next.file) : next.file.body == current.body
            if same { return nil }
        }
        let trial = try abilities.states()[Self.turnID]?.objectValue?["trial"]?.objectValue
        var kept: AbilityStore.File?
        if let trial, let current, let previous, trial["version"]?.stringValue == current.bodyDigest,
           trial["kept"]?.stringValue == abilities.versionKey(previous) {
            kept = try await turnText(previous.body, beside: previous, over: seed, key: key).file
        }
        try AbilityStore.withLock {
            guard try abilities.read(id: Self.turnID, slot: .current) == current,
                  try abilities.read(id: Self.turnID, slot: .previous) == previous,
                  try abilities.states()[Self.turnID]?.objectValue?["trial"]?.objectValue == trial else {
                throw ToolFailureError("The agent's turn program changed while the app's new turn was laid under it.", effects: .none)
            }
            if let before = kept ?? current { try abilities.write(before, slot: .previous, turn: nil) }
            try abilities.write(next.file, turn: nil)
            if let kept, let why = trial?["why"]?.stringValue {
                try abilities.changeTrial(id: Self.turnID, .reconcile(by: "stem"), turn: nil)
                try abilities.changeTrial(id: Self.turnID,
                    .open(version: next.file.bodyDigest, kept: abilities.versionKey(kept), why: why,
                          measure: trial?["measure"]?.stringValue, functions: trial?["functions"],
                          predecessor: trial?["trial_id"] ?? trial?["version"]), turn: nil)
            }
        }
        return CarriedTurn(from: current?.bodyDigest, to: next.file.bodyDigest, yours: next.yours, replaced: next.replaced)
    }
}
