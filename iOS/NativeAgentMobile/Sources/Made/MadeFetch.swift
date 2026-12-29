import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `MadeFetch.swift` | One thing being opened, the same one for everybody who opens it: the phone's own copy at once; a file on a message brought from the conversation in iCloud, a Make piece asked of the Mac in case it has a newer one; one bringing at a time, which outlives the screen that asked and is shown whole or not at all, one only seen in the conversation is brought quietly and not counted among what was opened; and what stopped it said beside what is already here |

@MainActor @Observable
final class MadeFetch {
    private struct Key: Hashable {
        let pairing: String?
        let subject: MadeThing.Subject
        let source: ConversationFile.Source
    }

    private struct Known {
        weak var fetch: MadeFetch?
    }

    private static var known: [Key: Known] = [:]
    private static let together = 4

    let thing: MadeThing
    let source: ConversationFile.Source
    private(set) var file: URL?
    private(set) var version: Int?
    private(set) var revision = ""
    private(set) var here = 0.0
    private(set) var isAsking = false
    private(set) var trouble: String?
    let pairing: String?
    @ObservationIgnored private var bringing: Task<Void, Never>?
    @ObservationIgnored private var parts: [Int: Data] = [:]
    @ObservationIgnored private var partial: (version: Int?, revision: String, size: Int)?

    static func of(_ thing: MadeThing, source: ConversationFile.Source = .current) -> MadeFetch {
        var thing = thing
        thing.returning = nil
        let key = Key(pairing: iCloudSyncEngine.shared.pairingFingerprint, subject: thing.subject, source: source)
        if let fetch = known[key]?.fetch { return fetch }
        let fetch = MadeFetch(thing, pairing: key.pairing, source: source)
        known = known.filter { $0.value.fetch != nil }
        known[key] = Known(fetch: fetch)
        return fetch
    }

    private init(_ thing: MadeThing, pairing: String?, source: ConversationFile.Source) {
        self.source = source
        self.thing = thing
        self.pairing = pairing
    }

    func glance() async {
        guard file == nil, let pairing, let held = await MadeShelf.shared.held(thing, pairing: pairing, opening: false, source: source),
              file == nil, pairing == iCloudSyncEngine.shared.pairingFingerprint else { return }
        show(held.file, version: held.held.version, revision: held.held.revision)
    }

    func open(quietly: Bool = false) async {
        guard let pairing else {
            trouble = "Pair this \(PhoneDevice.name) with your Mac to open this."
            return
        }
        if let bringing {
            await bringing.value
            if !quietly { _ = await MadeShelf.shared.held(thing, pairing: pairing, source: source) }
            return
        }
        let task = Task {
            isAsking = true
            trouble = nil
            await bring(pairing, quietly: quietly)
            isAsking = false
            bringing = nil
        }
        bringing = task
        await task.value
    }

    private func bring(_ pairing: String, quietly: Bool) async {
        let held = await MadeShelf.shared.held(thing, pairing: pairing, opening: !quietly, source: source)
        let arrived = FileManager.default.temporaryDirectory.appending(path: "made-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: arrived) }
        do {
            try iCloudSyncEngine.shared.checkMadePairing(pairing)
            if let held, held.file != file {
                show(held.file, version: held.held.version, revision: held.held.revision)
            }
            switch thing.subject {
            case .attachment(let conversation, let message, let id):
                guard held == nil else { return }
                file = nil
                let digest = try await ConversationShelf.shared.bring(id, of: message, in: conversation, to: arrived, source: source) { part in
                    Task { @MainActor in self.here = part }
                }
                try await keep(arrived, as: thing, revision: digest, quietly: quietly, pairing: pairing)
            case .piece(let ref, let version):
                let (first, bytes) = try await iCloudSyncEngine.shared.madeFilePart(.init(ref: ref, version: version, part: 0), pairing: pairing)
                guard held?.held.revision != first.revision || held?.held.version != first.version else { return }
                try await gather(first, bytes: bytes, of: ref, pairing: pairing)
                try await Self.write(parts, count: first.parts, to: arrived)
                try await keep(arrived, as: MadeThing(subject: thing.subject, name: first.name, type: first.type), version: first.version,
                               revision: first.revision, quietly: quietly, pairing: pairing)
                parts = [:]
            }
        } catch is CancellationError {
        } catch ZoneFailure.gone {
            trouble = "This file hasn\u{2019}t come over from your Mac yet."
        } catch {
            if case SyncError.responseUnconfirmed = error { trouble = file == nil ? "Your Mac hasn\u{2019}t answered yet." : nil }
            else { trouble = error.localizedDescription }
        }
    }

    private func keep(_ arrived: URL, as thing: MadeThing, version: Int? = nil, revision: String = "", quietly: Bool, pairing: String) async throws {
        try iCloudSyncEngine.shared.checkMadePairing(pairing)
        let kept = try await MadeShelf.shared.keep(arrived, as: thing, version: version, revision: revision, quietly: quietly, pairing: pairing)
        try iCloudSyncEngine.shared.checkMadePairing(pairing)
        show(kept, version: version, revision: revision)
    }

    private func show(_ kept: URL, version: Int?, revision: String) {
        self.revision = revision
        self.version = version
        file = kept
    }

    private func gather(_ first: MadeFilePart, bytes: Data, of ref: String, pairing: String) async throws {
        if partial?.version != first.version || partial?.revision != first.revision || partial?.size != first.size { parts = [:] }
        partial = (first.version, first.revision, first.size)
        parts[0] = bytes
        here = Double(parts.count) / Double(first.parts)
        guard first.parts > 1 else { return }
        let missing = (1..<first.parts).filter { parts[$0] == nil }
        try await withThrowingTaskGroup(of: (MadeFilePart, Data).self) { group in
            var asks = missing.map { MadeFileRequest(ref: ref, version: first.version, part: $0, revision: first.revision) }[...]
            for ask in asks.prefix(Self.together) { group.addTask { try await iCloudSyncEngine.shared.madeFilePart(ask, pairing: pairing) } }
            asks = asks.dropFirst(Self.together)
            while let (got, data) = try await group.next() {
                guard got.version == first.version, got.size == first.size else {
                    throw SyncError.persistence("This changed while it was coming over. Open it again.")
                }
                parts[got.part] = data
                here = Double(parts.count) / Double(first.parts)
                if let next = asks.popFirst() { group.addTask { try await iCloudSyncEngine.shared.madeFilePart(next, pairing: pairing) } }
            }
        }
    }

    @concurrent nonisolated private static func write(_ parts: [Int: Data], count: Int, to url: URL) async throws {
        func part(_ index: Int) throws -> Data {
            guard let data = parts[index] else { throw SyncError.persistence("Part of this didn’t arrive. Open it again.") }
            return data
        }
        try part(0).write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
        guard count > 1 else { return }
        let file = try FileHandle(forWritingTo: url)
        do {
            try file.seekToEnd()
            for index in 1..<count { try file.write(contentsOf: part(index)) }
        } catch {
            try? file.close()
            throw error
        }
        try file.close()
    }
}
