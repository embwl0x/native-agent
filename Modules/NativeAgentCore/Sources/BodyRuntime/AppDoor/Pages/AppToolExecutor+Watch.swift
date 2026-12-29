import MindCore
import DeskCore
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+Watch.swift` | Admit each read and bind its signals and GitHub targets for a watched Desk step |

extension AppToolExecutor {
    func checkSignal(_ signal: String, watching: Bool) throws {
        if signal.hasPrefix("session.changed:") || signal.hasPrefix("source.changed:")
            || signal.hasPrefix("desk.changed:") || signal.hasPrefix("happening:") {
            guard watching else {
                throw QueueRefusal(answer: Self.queueRefusal("Give a watch to listen for this signal."))
            }
            if signal.hasPrefix("session.changed:"), String(signal.dropFirst("session.changed:".count)).trimmedNonEmpty == nil {
                throw QueueRefusal(answer: Self.queueRefusal("Give the full session or thread id."))
            }
            if signal.hasPrefix("source.changed:"), GrantedSenses.Source(rawValue: String(signal.dropFirst("source.changed:".count))) == nil {
                throw QueueRefusal(answer: Self.queueRefusal("Choose a granted source from " + GrantedSenses.Source.allCases.map(\.rawValue).joined(separator: ", ") + "."))
            }
        }
    }

    @MainActor
    static func queueSignal(_ signal: String, store: DeskStore, turn: Turn) async throws -> String {
        if signal.hasPrefix("project.changed:") {
            guard let name = String(signal.dropFirst("project.changed:".count)).trimmedNonEmpty else {
                throw QueueRefusal(answer: Self.queueRefusal("Name the project or give its absolute path."))
            }
            do {
                let places = try await Projects.read(dataRoot: store.dataRoot, turn: turn, name: name)
                guard places.count == 1, let place = places.first else {
                    throw QueueRefusal(answer: Self.queueRefusal("I found \(places.count) matching projects. Give one known absolute path."))
                }
                return "file.changed:" + place.path
            } catch let refusal as QueueRefusal { throw refusal }
            catch { throw QueueRefusal(answer: Self.queueRefusal(error.localizedDescription)) }
        }
        if signal.hasPrefix("desk.changed:") {
            let id = String(signal.dropFirst("desk.changed:".count))
            guard let target = try await store.liveState().exactItem(id) else {
                throw QueueRefusal(answer: Self.queueRefusal("Give a Desk item such as desk.changed:desk.1."))
            }
            return "desk.changed:" + target.handle
        }
        if signal.hasPrefix("happening:") {
            let parts = signal.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, Happening.Kind(rawValue: String(parts[1])) != nil, !parts[2].isEmpty else {
                throw QueueRefusal(answer: Self.queueRefusal("Give happening:<kind>:<subject>."))
            }
        }
        return signal
    }

    @MainActor
    func watchedAction(_ call: [String: JSONValue], binding: Bool, store: DeskStore, turn: Turn, surface: String) async throws -> JSONValue {
        @MainActor func checked(_ read: [String: JSONValue]) async throws -> JSONValue {
            let id = read["action"]?.stringValue ?? ""
            if let refusal = SchedulerJobNormalizer.watchRefusal(action: id, input: read["args"]?.objectValue ?? [:], turn: turn) {
                throw QueueRefusal(answer: Self.queueRefusal(refusal))
            }
            if binding && id == "github.read" { return try await GitHub.watched(read, root: store.dataRoot, turn: turn, surface: surface) }
            return .object(read)
        }
        guard var question = call["watch"]?.objectValue else { return try await checked(call) }
        let declared = try LiveFaces.Read.declaration(question["reads"] ?? .null, watching: true)
        var reads: [String: JSONValue] = [:]
        for (name, read) in declared {
            var on: [JSONValue] = []
            for signal in read.on {
                try checkSignal(signal, watching: true)
                let pattern = binding ? try await Self.queueSignal(signal, store: store, turn: turn) : signal
                on.append(.string(pattern))
            }
            var fields = read.json.objectValue ?? [:]
            if !on.isEmpty { fields["on"] = .array(on) }
            reads[name] = try await checked(fields)
        }
        question["reads"] = .object(reads)
        var result = call
        result["watch"] = .object(question)
        return .object(result)
    }
}
