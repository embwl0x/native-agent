import CoreServices
import DeskCore
@unsafe @preconcurrency import EventKit
import Foundation
import MacNerves
import NativeAgentCore
import PersistenceCore
// Blueprint: | `GrantedSenses+Gates.swift` | Whether a source may be read now, from Trust's switch, the shared folders and macOS's own grant as they stand, never asking for either; which reader each source has; and what changed under a shared folder |

extension GrantedSenses {
    private static let namedAtOnce = 100

    static func gate(_ sense: Sense, dataRoot: URL) -> Gate {
        do {
            guard try !PermissionLaw.pauseEnabled(policy: TrustCenter(dataRoot: dataRoot).loadSavedPolicyChecked()) else {
                return .unknown("everything is paused.")
            }
            let grants = try MacIntegrationPermissionStore(dataRoot: dataRoot).snapshotNowChecked()
            switch sense.source {
            case .calendar:
                guard grants.allows(MacIntegrationID.calendar, mode: .read) else { return .off }
                return gate(LocalPIMConnectorActions.currentEventKitAuthorization(for: .event))
            case .reminders:
                guard grants.allows(MacIntegrationID.reminders, mode: .read) else { return .off }
                return gate(LocalPIMConnectorActions.currentEventKitAuthorization(for: .reminder))
            case .mail:
                guard grants.allows(MacIntegrationID.mail, mode: .read) else { return .off }
                guard let gap = MacIntegrationFacade.mailReadPathGap() else { return .open }
                return gap.status == "needs_permission" ? .off : .unknown(gap.next ?? gap.word)
            case .messages:
                guard grants.allows(MacIntegrationID.messages, mode: .read) else { return .off }
                do { try FileHandle(forReadingFrom: messagesFile).close() }
                catch CocoaError.fileReadNoPermission { return .off }
                return .open
            case .files:
                let shared = try ConnectorRegistryActions.listWorkspaces(root: dataRoot)
                guard let folder = sense.folder,
                      shared.contains(where: { $0.id == folder.id && $0.path == folder.path && $0.permissions.contains("read") }) else { return .off }
                _ = try canonical(folder.path)
                return .open
            }
        } catch { return .unknown(error.localizedDescription) }
    }

    static func canonical(_ path: String) throws -> String {
        guard let whole = try URL(fileURLWithPath: path).resourceValues(forKeys: [.canonicalPathKey]).canonicalPath else {
            throw PersistenceCoreError.ioFailure("macOS gave no full path for \(path).")
        }
        return whole
    }

    static func identity(ofFolder path: String) throws -> String {
        let folder = try URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey, .fileIdentifierKey])
        return (folder.volumeUUIDString ?? "") + ":" + (folder.fileIdentifier.map { String($0) } ?? "")
    }

    private static func gate(_ authorization: LocalPIMConnectorActions.EventKitAuthorization) -> Gate {
        switch authorization {
        case .granted: .open
        case .limited, .denied, .restricted, .notDetermined: .off
        case .unknown: .unknown("macOS did not say whether it is granted.")
        }
    }

    static func read(_ sense: Sense, held: Held?, dataRoot: URL) async throws -> Reading? {
        let now = Date()
        return switch sense.source {
        case .calendar: await calendar(held: held, at: now)
        case .reminders: try await reminders(held: held, at: now)
        case .mail: try await mail(held: held, at: now)
        case .messages: try await messages(held: held, at: now, dataRoot: dataRoot)
        case .files: nil
        }
    }

    static func folderNews(_ batch: SharedFolderEvents.Batch, folder: WorkspaceRecord, sense: Sense, dataRoot: URL) throws -> News {
        var held = try Self.held(sense, dataRoot: dataRoot) ?? Held(readAt: Date())
        held.generation += 1
        held.readAt = Date()
        held.event = max(held.event ?? 0, batch.through)
        let place = try canonical(folder.path), mine = try canonical(dataRoot.path)
        var flags: [String: FSEventStreamEventFlags] = [:], uncounted = false
        for change in batch.changes {
            if change.has(kFSEventStreamEventFlagMustScanSubDirs) { uncounted = true }
            guard change.has(kFSEventStreamEventFlagItemIsFile), let inside = NativeAgentWorkspaceRoot.relativePath(change.path, under: place),
                  !inside.isEmpty, !inside.split(separator: "/").contains(where: { $0.hasPrefix(".") || $0.hasPrefix("~$") }),
                  NativeAgentWorkspaceRoot.relativePath(change.path, under: mine) == nil else { continue }
            flags[inside, default: 0] |= change.flags
        }
        let content = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
            | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemModified)
        var changes: [Change] = []
        for (inside, seen) in flags.sorted(by: { $0.key < $1.key }) where seen & content != 0 {
            let exists: Bool
            do { exists = try URL(fileURLWithPath: place).appendingPathComponent(inside).checkResourceIsReachable() }
            catch CocoaError.fileReadNoSuchFile { exists = false }
            catch { continue }
            let made = seen & FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated) != 0
            let renamed = seen & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed) != 0
            guard exists || !made else { continue }
            let what = !exists ? "gone" : made && !renamed ? "new" : "changed"
            changes.append(Change(id: inside, digest: what, words: "\(inside) is \(what) in the shared folder \(folder.name).", outside: true))
        }
        if changes.count > namedAtOnce {
            changes = [Change(id: folder.id, digest: digest(changes.map { $0.id + ":" + $0.digest }),
                words: "\(changes.count) files changed at once in the shared folder \(folder.name). Read the folder to see what is there now.", outside: true)]
        }
        if uncounted {
            changes.append(Change(id: folder.id, digest: "many",
                words: "Many files changed at once in the shared folder \(folder.name); macOS did not name them.", outside: true))
        }
        return News(changes: changes, next: held)
    }
}
