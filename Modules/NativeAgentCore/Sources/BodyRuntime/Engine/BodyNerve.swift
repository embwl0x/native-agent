import MindCore
import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `BodyNerve.swift` | `BodyNerve`: each beat re-reads the body; a newly felt deviation becomes a somatic signal and a fault owes repair, kept with why it is owed (a failure settles only by a pass) |


public actor BodyNerve {
    struct Memory: Codable, Equatable {
        var felt: [String: OrganBody.Mark] = [:]
        var owed: [String: OrganRecord.Deviation.Kind] = [:]

        init(felt: [String: OrganBody.Mark] = [:], owed: [String: OrganRecord.Deviation.Kind] = [:]) {
            self.felt = felt
            self.owed = owed
        }

        private enum CodingKeys: String, CodingKey { case felt, owed }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            felt = try container.decodeIfPresent([String: OrganBody.Mark].self, forKey: .felt) ?? [:]
            if let organs = try? container.decode([String].self, forKey: .owed) {
                guard Set(organs).count == organs.count else {
                    throw DecodingError.dataCorruptedError(forKey: .owed, in: container,
                        debugDescription: "The body nerve contains duplicate owed organs.")
                }
                owed = Dictionary(uniqueKeysWithValues: organs.map { ($0, .failed) })
            } else {
                owed = try container.decodeIfPresent([String: OrganRecord.Deviation.Kind].self, forKey: .owed) ?? [:]
            }
        }
    }

    private let dataRoot: URL
    private var feeling = false
    private var again = false
    private var completed: Set<String> = []
    private var swept: Set<String> = []

    public init(dataRoot: URL) {
        self.dataRoot = dataRoot
    }

    var memoryURL: URL { dataRoot.appendingPathComponent("mind/body_nerve.json") }

    public func feel(_ pulse: OrganPulse) async {
        if pulse.outcome == .worked || pulse.outcome == .nothing { completed.insert(pulse.organ) }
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
        catch is CancellationError { return }
        catch {
            await RepairOwed.owe(dataRoot, id: UUID().uuidString.lowercased(), kind: .run, steeredBy: [],
                operation: Self.recordOperation, owner: "mind.body",
                words: "The organ record could not be read: \(error.localizedDescription).",
                lever: "Read mind.body and repair its named record; the next body beat reads it again.").value
            return
        }
        guard let body = read else { return }
        await RepairOwed.settle(dataRoot, operation: Self.recordOperation, evidence: .init(source: "mind.body", id: "read")).value
        let retained = Result { try readMemory() }
        if case .failure(let error) = retained {
            oweMemory("What my body has felt could not be read: \(error.localizedDescription).")
        }
        let saved = try? retained.get()
        let memory = saved ?? Memory()
        let busy = Set(body.lines.filter { $0.latest.outcome == .busy }.map(\.organ))
        let passedClean = Set(body.lines.filter(\.passedAfterFault).map(\.organ))
        let settled = Set(memory.owed.compactMap { organ, kind in
            completed.contains(organ) || passedClean.contains(organ) || (kind == .stuck && busy.contains(organ)) ? organ : nil
        })
        let passed = completed
        let unfelt = body.unfelt(memory.felt)
        var owed = memory.owed.filter { !settled.contains($0.key) }
        let owing = unfelt.filter { line in
            guard let kind = line.deviation?.kind, kind == .failed || kind == .stuck else { return false }
            return owed[line.organ] == nil
        }
        for line in owing { owed[line.organ] = line.deviation?.kind }
        for line in unfelt where line.deviation?.kind == .failed && owed[line.organ] == .stuck { owed[line.organ] = .failed }
        for organ in passed.subtracting(swept) where memory.owed[organ] == nil {
            guard let line = body.lines.first(where: { $0.organ == organ }), line.deviation == nil,
                  line.latest.outcome == .worked || line.latest.outcome == .nothing else { continue }
            swept.insert(organ)
            RepairOwed.settle(dataRoot, operation: Self.operation(organ), evidence: .init(source: "beat", id: organ))
        }
        let next = Memory(felt: body.marks(feeling: unfelt, over: memory.felt), owed: owed)
        if next == saved {
            completed.subtract(passed)
            return
        }
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let bytes = try encoder.encode(next)
            try DurableFiles.writeDataAtomicDurable(bytes, to: memoryURL, replacingDamaged: saved == nil)
            RepairOwed.settle(dataRoot, operation: Self.memoryOperation, evidence: .init(source: "mind/body_nerve.json", id: "written"))
        } catch {
            oweMemory("What my body has felt could not be saved: \(error.localizedDescription).")
            return
        }
        completed.subtract(passed)
        for organ in settled {
            RepairOwed.settle(dataRoot, operation: Self.operation(organ), evidence: .init(source: "beat", id: organ))
        }
        for line in owing {
            guard let deviation = line.deviation else { continue }
            let steering = line.organ.hasPrefix("agent:") ? ["unrecorded"] : []
            RepairOwed.owe(dataRoot, id: UUID().uuidString.lowercased(), kind: .run, steeredBy: steering,
                           operation: Self.operation(line.organ), owner: line.organ,
                           words: "My \(OrganBody.name(line.organ)) \(deviation.why).",
                           lever: "Read mind.body for its last beats and repair the cause its note names; its next completed pass settles this.")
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

    private func readMemory() throws -> Memory {
        let data: Data
        do { data = try Data(contentsOf: memoryURL) }
        catch let error as CocoaError where error.isFileAbsent { return Memory() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Memory.self, from: data)
    }

    private func oweMemory(_ words: String) {
        RepairOwed.owe(dataRoot, id: UUID().uuidString.lowercased(), kind: .run, steeredBy: [],
                       operation: Self.memoryOperation, owner: "mind/body_nerve.json", words: words,
                       lever: "The next body beat rebuilds what the body has felt. Run mind.rhythm to produce a beat now.")
    }

    static let memoryOperation = "body.nerve.memory"
    static let recordOperation = "body.nerve.record"

    static func operation(_ organ: String) -> String { "organ:" + organ }
}
