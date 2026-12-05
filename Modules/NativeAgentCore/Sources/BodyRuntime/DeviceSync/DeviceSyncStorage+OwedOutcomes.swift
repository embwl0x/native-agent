import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DeviceSyncStorage+OwedOutcomes.swift` | Retained phone outcome scan and revision-checked read cache. |

extension DeviceSyncStorage {
    func owedOutcomes(dataRoot: URL) throws -> ([BridgeMessage], [String]) {
        let directory = dataRoot.appendingPathComponent("icloud/chat_transactions", isDirectory: true)
        let directoryKey = directory.standardizedFileURL
        let preStamp = SnapshotTailOpLog.fileStamp(directory)
        if let preStamp, case .present = preStamp,
           let cached = owedOutcomesCache, cached.directory == directoryKey, cached.stamp == preStamp {
            return (cached.messages, [])
        }
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
        catch CocoaError.fileReadNoSuchFile {
            owedOutcomesCache = nil
            files = []
        } catch {
            owedOutcomesCache = nil
            throw error
        }
        var retained: [URL: SnapshotTailOpLog.FileStamp] = [:]
        var messages: [BridgeMessage] = []
        var gaps: [String] = []
        let decoder = JSONDecoder()
        for file in files.filter({ $0.pathExtension == "json" }).sorted(by: { $0.path < $1.path }) {
            var revision = SnapshotTailOpLog.fileStamp(file)
            if let cached = nonOutcomeRevisions[file], cached == revision {
                retained[file] = cached
                continue
            }
            do {
                for attempt in 0..<2 {
                    let read = Result { try decoder.decode(iCloudBridge.ChatRecord.self, from: Data(contentsOf: file)) }
                    let current = SnapshotTailOpLog.fileStamp(file)
                    guard let checked = revision, case .present = checked, checked == current else {
                        if attempt == 1 { throw PersistenceCoreError.ioFailure("Phone transaction changed while reading \(file.path)") }
                        revision = current
                        continue
                    }
                    let row = try read.get()
                    guard !row.msgId.isEmpty, !row.state.isEmpty, iCloudBridge.chatURL(row.msgId, dataRoot: dataRoot) == file,
                          row.action == "chat", ["ios_to_mac", "mac_to_ios"].contains(row.direction),
                          row.state != "publication_owed" || (row.outboundMessage != nil && row.direction == "mac_to_ios"),
                          row.outboundMessage.map({ $0.id == row.msgId }) ?? true else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    if row.direction == "mac_to_ios", row.state != "completed", let saved = row.outboundMessage,
                       iCloudBridge.isOutcomePublication(saved.metadata) {
                        messages.append(saved)
                    } else {
                        retained[file] = checked
                    }
                    break
                }
            } catch { gaps.append("\(file.lastPathComponent): \(error.localizedDescription)") }
        }
        nonOutcomeRevisions = retained
        if gaps.isEmpty, let preStamp, case .present = preStamp,
           SnapshotTailOpLog.fileStamp(directory) == preStamp {
            owedOutcomesCache = (directoryKey, preStamp, messages)
        } else {
            owedOutcomesCache = nil
        }
        return (messages, gaps)
    }
}
