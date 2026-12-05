import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
import DeskCore
// Blueprint: | `NativeAgentEngine+LaunchSeeds.swift` | Install, follow and retire bundled ability seeds |

extension NativeAgentEngine {
    static func installBundledParts(dataRoot: URL, resources: URL?) async {
        let abilities = AbilityStore(dataRoot: dataRoot)
        var failures: [String] = []
        var moved: [(id: String, from: String, to: String)] = []
        var currentSeeds = 0, preparedAdmissions = 0
        do {
            guard let resources else {
                throw ToolFailureError("The app's resource directory is unavailable; bundled programs could not be installed.", effects: .none)
            }
            let bundled = AbilityStore(dataRoot: resources)
            let seeds = try AbilityStore.seedCatalog(resources: resources).sorted { $0.path < $1.path }.map { url in (url, Result { try AbilityStore.decode(
                url) }) }
            // Require a readable whole bundle before disabling untouched seeds.
            do {
                let shipped = try seeds.map { try $0.1.get().id }
                try fadeRetiredSeeds(abilities, shipped: Set(shipped))
            } catch { failures.append("retired seeds: \(error.localizedDescription)") }
            // Launch owns no enclosing turn or operation; admission and installation share this explicit operation.
            let invocation = ChatToolInvocation()
            let execution = AppActionExecution(invocation: invocation, deadlines: invocation.deadlines,
                turnWork: .init(toolInvocation: invocation))
            let host = AppToolExecutor.authoredProgramHost(dataRoot: dataRoot, jobStore: AgentJobStore(dataRoot: dataRoot), turn: nil, execution: execution) { _, _, _, _ in nil }
            let parts = Parts(root: dataRoot), programs = OwnedProgramStore(root: abilities.root)
            let admission = Parts.Invocation(host: host, execution: .init(turn: nil, surface: "launch", deadlines: execution.deadlines))
            for (url, decoded) in seeds {
                do {
                    let seed = try decoded.get()
                    guard try bundled.path(id: seed.id, pathExtension: seed.pathExtension) == url else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    var bundle = seed.bodyDigest
                    defer { recordSeed(seed, bundle: bundle, source: url, abilities: abilities) }
                    let current = try abilities.read(id: seed.id, slot: .current)
                    if current == nil, try abilities.contains(id: seed.id) { continue }
                    let candidate: OwnedProgramStore.Candidate
                    if seed.kind == .part {
                        candidate = try await parts.seedCandidate(seed, invocation: admission)
                    } else {
                        let analysis = try await OwnedProgramRunner(dataRoot: dataRoot).analyze(seed.body)
                        candidate = try OwnedProgramStore.turnCandidate(seed, analysis: analysis)
                    }
                    bundle = candidate.digest
                    let unsealed = ["proof", "record", "candidate"]
                    let shippedUnsealed = current.map { !AbilityStore.isSeed($0) && $0.body == seed.body
                        && $0.metadata.filter { !unsealed.contains($0.key) } == seed.metadata.filter { !unsealed.contains($0.key) } } ?? false
                    if let current, !AbilityStore.isSeed(current), !shippedUnsealed,
                       try seed.kind != .part || !programs.samePart(current, as: candidate) {
                        try tellShippedBeside(current, shipped: seed, digest: candidate.digest, source: url, dataRoot: dataRoot)
                        continue
                    }
                    let kept: AbilityStore.File
                    if seed.kind == .part {
                        guard let admitted = try await parts.bundledSeed(seed, candidate: candidate, invocation: admission) else {
                            currentSeeds += 1
                            continue
                        }
                        kept = admitted
                    } else {
                        guard case .int(let version)? = seed.metadata["version"] else { throw CocoaError(.fileReadCorruptFile) }
                        if try programs.isCurrentSeed(candidate, version: version) {
                            currentSeeds += 1
                            continue
                        }
                        kept = try programs.bundledSeed(candidate, version: version,
                            key: await SwiftNativeManifestSigner(dataRoot: dataRoot).loadOrCreateSigningKey())
                    }
                    preparedAdmissions += 1
                    var followed: String?
                    let displaced = try abilities.installSeed(kept, turn: nil) { current in
                        if AbilityStore.isSeed(current) {
                            guard let digest = current.metadata["candidate"]?.objectValue?["program"]?.objectValue?["version"]?.stringValue else {
                                throw ToolFailureError("""
                                    Installed seed \(current.id) has no sealed candidate identity. Preserve its bytes and repair its authored source before \
                                    upgrading.
                                    """, effects: .none,
                                    code: "seed_identity_missing",
                                        instruction: "Read this ability and repair its missing sealed candidate through its authoring owner.",
                                        recovery: .inspect)
                            }
                            guard let key = try SwiftNativeManifestSigner(dataRoot: dataRoot).existingSigningKey() else {
                                throw ManifestSigningError.keyUnavailable("Installed seed authority is missing")
                            }
                            _ = try programs.proof(current, key: key)
                            followed = digest
                        }
                        if followed != nil, seed.kind == .turn, current.bodyDigest == kept.bodyDigest, current.part == kept.part,
                           current.metadata["version"] == kept.metadata["version"] { return true }
                        return try shippedUnsealed || seed.kind == .part && programs.samePart(current, as: candidate)
                    }
                    if displaced != nil, let followed { moved.append((seed.id, followed, candidate.digest)) }
                } catch {
                    failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
        } catch {
            failures.append(error.localizedDescription)
        }
        tellFollowedChanged(moved, dataRoot: dataRoot)
        AbilityFilesCheck.recordSeedInstallation(failures: failures, current: currentSeeds,
            prepared: preparedAdmissions, root: dataRoot)
        // Doctor's reading publishes on its own; launch never waits for it.
        if !failures.isEmpty {
            await retainLaunchWork {
                await DoctorReadout.recordReadings([await AbilityFilesCheck(root: dataRoot).run()], dataRoot: dataRoot)
            }
        }
    }

    private static func tellFollowedChanged(_ moved: [(id: String, from: String, to: String)], dataRoot: URL) {
        guard !moved.isEmpty else { return }
        let lines = moved.map { "\($0.id) \($0.from.prefix(12)) → \($0.to.prefix(12))" }.joined(separator: "; ")
        Attention.post(Happening(.body, subject: "parts", door: "stem", who: "self",
            words: "Parts I follow changed with the app: \(lines). Each earlier version stays as <id>.prev.",
            once: "shipped:" + moved.map { $0.id + ":" + $0.to }.joined(separator: ",")), dataRoot: dataRoot)
    }

    private static func tellShippedBeside(_ own: AbilityStore.File, shipped: AbilityStore.File, digest: String, source: URL, dataRoot: URL) throws {
        guard let description = shipped.record["description"]?.stringValue, !description.isEmpty else {
            throw ToolFailureError("Bundled program \(shipped.id) needs a description of what it changes in its record.", effects: .none)
        }
        let id = own.id
        Attention.post(Happening(.body, subject: "part:" + id, door: "stem", who: "self",
            words: """
                The shipped \(id) is at version \(digest.prefix(12)); yours is your own and stays as it is. \
                \(description) ability.read {id:"\(id)"} shows yours; read the shipped source beside it, \
                merge from it or leave it.
                """,
            once: "shipped:" + id + ":" + digest, shows: "Shipped source: " + source.path), dataRoot: dataRoot)
    }

    private static func recordSeed(_ seed: AbilityStore.File, bundle: String, source: URL, abilities: AbilityStore) {
        do {
            guard let installed = try abilities.read(id: seed.id, slot: .current) else {
                ModuleLog.app("[seeds] resource=%@ installed=missing bundle=%@; selection unavailable", source.lastPathComponent, bundle)
                return
            }
            let sealed = installed.metadata["candidate"]?.objectValue?["program"]?.objectValue?["version"]?.stringValue
            let state = AbilityStore.isSeed(installed) ? "follows" : installed.bodyDigest == seed.bodyDigest ? "hers" : "beside"
            ModuleLog.app("[seeds] resource=%@ installed=%@ bundle=%@ %@", source.lastPathComponent, AbilityStore.isSeed(installed) ? sealed ?? "unidentified" : installed.bodyDigest, bundle, state)
        } catch {
            ModuleLog.app("[seeds] resource=%@ installed=unavailable bundle=%@; %@", source.lastPathComponent, bundle, error.localizedDescription)
        }
    }

    // Disable only untouched unbundled seeds; edited or re-enabled parts belong to the agent.
    // A seed whose sealed version cannot be loaded stays as it is and is named; the others still fade.
    private static func fadeRetiredSeeds(_ abilities: AbilityStore, shipped: Set<String>) throws {
        try AbilityStore.withLock {
            let programs = OwnedProgramStore(root: abilities.root)
            var unloadable: [String] = []
            let retired = Set(try abilities.files(kind: .part, includeProposals: false).filter { file in
                guard AbilityStore.isSeed(file), !shipped.contains(file.id), case .object(let proof)? = file.metadata["proof"],
                      case .string(let digest)? = proof["candidate"] else { return false }
                do { _ = try programs.load(id: file.id, digest: digest) }
                catch {
                    unloadable.append("\(file.id): \(error.localizedDescription)")
                    return false
                }
                return true
            }.map(\.id))
            if !retired.isEmpty, case .array(var rows) = try abilities.registry(kind: .part) {
                var faded = false
                for index in rows.indices {
                    guard case .object(var row) = rows[index], case .string(let id)? = row["id"], retired.contains(id),
                          row["status"] != .string("disabled"), row["enabledAt"] == nil else { continue }
                    row["status"] = .string("disabled")
                    row["disabledReason"] = .string("No longer shipped with the app; restore it to use it again.")
                    rows[index] = .object(row); faded = true
                }
                if faded { try abilities.saveRegistry(.array(rows), kind: .part, turn: nil) }
            }
            if !unloadable.isEmpty {
                throw PersistenceCoreError.ioFailure("Not faded, their sealed version unloadable: " + unloadable.joined(separator: "; "))
            }
        }
    }
}
