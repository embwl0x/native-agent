import MindCore
import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `BodyNerve.swift` | `BodyNerve`: each beat re-reads the body, and a newly felt deviation becomes a somatic signal |


public actor BodyNerve {
    private struct Memory: Codable, Sendable, Equatable {
        var felt: [String: OrganBody.Mark] = [:]
    }

    private let memory: Kept<Memory>
    private var feeling = false
    private var again = false

    public init(dataRoot: URL) {
        memory = .at(dataRoot.appendingPathComponent("mind/body_nerve.json"), empty: Memory(),
                     form: .json([.sortedKeys], iso8601: true))
    }

    public func feel() async {
        guard !feeling else { again = true; return }
        feeling = true
        defer { feeling = false }
        repeat {
            again = false
            await integrate()
        } while again
    }

    private func integrate() async {
        let read: OrganBody?
        do { read = try await OrganBody.read() }
        catch {
            if !(error is CancellationError) { nativeLog("body: the organ record could not be read: %@", error.localizedDescription) }
            return
        }
        guard let body = read else { return }
        let unfelt: [OrganBody.Line]
        do {
            unfelt = try memory.edit(.startOver) { memory in
                let unfelt = body.unfelt(memory.felt)
                memory.felt = body.marks(feeling: unfelt, over: memory.felt)
                return unfelt
            }
        } catch {
            nativeLog("body: what the body has felt could not be saved: %@", error.localizedDescription)
            return
        }
        guard !unfelt.isEmpty else { return }
        Task {
            guard let cognition = NativeAgentEngine.liveCognition else { return }
            for line in unfelt {
                guard let deviation = line.deviation else { continue }
                await cognition.ingestOrganismSignal(kind: .organDeviated, sourceOrgan: "organ." + line.organ,
                    metadata: ["deviation": .string(deviation.kind.rawValue), "size": .int(Int64(deviation.size))])
            }
        }
    }
}
