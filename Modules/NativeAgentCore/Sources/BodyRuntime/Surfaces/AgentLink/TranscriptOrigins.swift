import Darwin
import Foundation
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `TranscriptOrigins.swift` | Which agent started each run, read from a conversation's transcript and only onward from what was read before |

final class TranscriptOrigins: Sendable {
  private struct Indexed {
    var stamp: SnapshotTailOpLog.FileStamp = .absent
    var offset: UInt64 = 0
    var agents: [String: String?] = [:]
  }
  private let transcripts = Mutex<[String: Indexed]>([:])

  func agent(forRun run: String, in path: URL) throws -> String? {
    try transcripts.withLock { try agent(forRun: run, in: path, transcripts: &$0) }
  }

  private func agent(forRun run: String, in path: URL, transcripts: inout [String: Indexed]) throws -> String? {
    let handle: FileHandle
    do { handle = try FileHandle(forReadingFrom: path) }
    catch let error as CocoaError where error.isFileAbsent {
      transcripts.removeValue(forKey: path.path)
      return nil
    }
    defer { try? handle.close() }
    var info = stat()
    guard unsafe fstat(handle.fileDescriptor, &info) == 0 else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0 else {
      throw PersistenceCoreError.ioFailure("The conversation transcript is not a regular file.")
    }
    let stamp = SnapshotTailOpLog.FileStamp(info)
    let size = UInt64(info.st_size)
    func stillHasPrefix(_ current: SnapshotTailOpLog.FileStamp?) -> Bool {
      if current == stamp { return true }
      guard case .present(let device, let inode, let currentSize, _, _, _, _)? = current else { return false }
      return device == info.st_dev && inode == info.st_ino && currentSize > info.st_size
    }
    var indexed = transcripts[path.path] ?? Indexed()
    if indexed.stamp == stamp {
      guard stillHasPrefix(SnapshotTailOpLog.fileStamp(path)) else {
        throw PersistenceCoreError.ioFailure(
            "The conversation transcript was replaced while its origins were being read. Read it again for current provenance.")
      }
      return indexed.agents[run] ?? nil
    }
    if case .present(let device, let inode, let previousSize, _, _, _, _) = indexed.stamp,
       device == info.st_dev, inode == info.st_ino, size > UInt64(previousSize) {
    } else {
      indexed = Indexed()
    }
    if size > indexed.offset {
      try handle.seek(toOffset: indexed.offset)
      let remaining = size - indexed.offset
      guard let count = Int(exactly: remaining) else {
        throw PersistenceCoreError.ioFailure("The conversation transcript prefix is too large to read.")
      }
      var data = Data()
      while data.count < count {
        guard let chunk = try handle.read(upToCount: count - data.count), !chunk.isEmpty else {
          throw PersistenceCoreError.ioFailure("The conversation transcript shrank while its origins were being read. Read it again for current provenance.")
        }
        data.append(chunk)
      }
      let end = data.lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? data.startIndex
      for line in data[data.startIndex..<end].split(separator: UInt8(ascii: "\n")) {
        guard let saved = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
        let row = saved["row"] as? [String: Any] ?? saved
        guard row["role"] as? String == "user", let runId = row["runId"] as? String,
              let metadata = row["metadata"] as? [String: Any],
              let origin = metadata["origin"] as? [String: Any] else { continue }
        indexed.agents[runId] = .some(origin["agent"] as? String)
      }
      indexed.offset += UInt64(end - data.startIndex)
    }
    var after = stat()
    guard unsafe fstat(handle.fileDescriptor, &after) == 0 else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    guard stillHasPrefix(SnapshotTailOpLog.FileStamp(after)), stillHasPrefix(SnapshotTailOpLog.fileStamp(path)) else {
      throw PersistenceCoreError.ioFailure("The conversation transcript changed while its origins were being read. Read it again for current provenance.")
    }
    indexed.stamp = stamp
    transcripts[path.path] = indexed
    return indexed.agents[run] ?? nil
  }
}
