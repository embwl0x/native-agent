import Darwin
import Foundation
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `CopyStanding.swift` | What a copy stands on, answered once for the daily rhythm, Doctor, the app's readings and the page: the worst of its own archive and every pack it names, or not known while iCloud holds a record of one |

public struct CopyStanding: Equatable, Sendable {
    public enum Reading: Equatable, Sendable {
        case inCloud
        case sending(left: Int)
        case onThisMac
        case missing([String])
        case unreadable(String)
        case unknown
    }

    public let reading: Reading
    public let parts: Int
    public let verified: Bool
    let onDisk: Bool

    public var isSound: Bool {
        switch reading {
        case .inCloud, .sending, .onThisMac: true
        case .missing, .unreadable, .unknown: false
        }
    }

    public var isUnknown: Bool { reading == .unknown }

    public var words: String {
        switch reading {
        case .inCloud: "in iCloud"
        case .sending(let left): parts == 1 ? "still uploading" : "still uploading, \(parts - left) of \(parts) parts there"
        case .onThisMac: "only on this Mac"
        case .missing(let names): names.count == 1 ? "missing a part it needs (\(names[0]))" : "missing \(names.count) parts it needs"
        case .unreadable(let why): "cannot be read: " + why
        case .unknown: "not known yet: iCloud has not brought its record to this Mac"
        }
    }

    public var evidence: String { words + (isSound ? (verified ? ", every part read and verified" : ", its parts present but not all read since I opened") : "") }
}

extension CopyShelf {
    private struct Checked: Sendable {
        let generation: PhysiologySelfWriteRegistry.FileGeneration
        let sha256: String
    }

    private static let checked = Mutex<[String: Checked]>([:])

    static func noteChecked(_ archive: URL, receipt: CopyReceipt) throws {
        guard let info = try CopyFiles.entry(archive), info.st_size == receipt.sizeBytes else {
            throw CopyFiles.error(500, "The copy changed as it was put in its folder.")
        }
        checked.withLock { $0[archive.path] = Checked(generation: .from(info), sha256: receipt.archiveSHA256) }
    }

    static func isVerified(_ archive: URL, receipt: CopyReceipt, checking: Bool) throws -> Bool? {
        guard let info = try CopyFiles.entry(archive) else { return nil }
        guard info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
        let generation = PhysiologySelfWriteRegistry.FileGeneration.from(info)
        if let known = checked.withLock({ $0[archive.path] }), known.generation == generation { return known.sha256 == receipt.archiveSHA256 }
        guard checking else { return nil }
        let digest = try CopyFiles.digest(archive).sha256
        guard let after = try CopyFiles.entry(archive), PhysiologySelfWriteRegistry.FileGeneration.from(after) == generation else { return nil }
        checked.withLock { $0[archive.path] = Checked(generation: generation, sha256: digest) }
        return digest == receipt.archiveSHA256
    }

    static func standing(of copy: LifeCopy, checking: Bool = false) -> CopyStanding {
        let parts = copy.parts
        func answer(_ reading: CopyStanding.Reading, _ verified: Bool = false, onDisk: Bool = false) -> CopyStanding {
            CopyStanding(reading: reading, parts: parts.count, verified: verified, onDisk: onDisk)
        }
        if let trouble = copy.trouble { return answer(.unreadable(trouble)) }
        guard copy.form == .packed else { return answer(copy.place.cloud ? folderStanding(copy.url) : .onThisMac, onDisk: !copy.place.cloud) }
        guard !copy.recordAway else { return answer(.unknown) }
        var missing: [String] = []
        var unknown = false
        var waiting = 0
        var verified = true
        var onDisk = true
        for name in parts {
            let folder = copy.place.folder.appendingPathComponent(name, isDirectory: true)
            let archive = folder.appendingPathComponent(CopyReceipt.archiveName)
            do {
                guard let info = try CopyFiles.entry(archive) else {
                    missing.append(name)
                    continue
                }
                if info.st_flags & UInt32(SF_DATALESS) != 0 { onDisk = false }
                guard let receipt = try Self.receipt(in: folder) else {
                    if try CopyFiles.exists(folder.appendingPathComponent(CopyReceipt.filename)) { unknown = true } else { missing.append(name) }
                    continue
                }
                guard info.st_size == receipt.sizeBytes else { return answer(.unreadable("\(name) is not the size its record says")) }
                switch try isVerified(archive, receipt: receipt, checking: checking) {
                case false?: return answer(.unreadable("the bytes of \(name) are not the ones I wrote"))
                case nil: verified = false
                case true?: break
                }
                guard copy.place.cloud else { continue }
                switch try CloudFiles.sending(archive) {
                case .sent: break
                case .waiting: waiting += 1
                case .failed(let why): return answer(.unreadable("iCloud could not take \(name): \(why)"))
                }
            } catch { return answer(.unreadable("\(name): \(error.localizedDescription)")) }
        }
        if !missing.isEmpty { return answer(.missing(missing)) }
        guard !unknown else { return answer(.unknown) }
        guard copy.place.cloud else { return answer(.onThisMac, verified, onDisk: onDisk) }
        return answer(waiting == 0 ? .inCloud : .sending(left: waiting), verified, onDisk: onDisk)
    }

    private static func folderStanding(_ folder: URL) -> CopyStanding.Reading {
        do {
            return switch try CloudFiles.sending(folder.appendingPathComponent(CopyManifest.filename)) {
            case .sent: .inCloud
            case .waiting: .sending(left: 1)
            case .failed(let why): .unreadable("iCloud could not take it: \(why)")
            }
        } catch { return .unreadable(error.localizedDescription) }
    }
}
