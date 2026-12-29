import Darwin
import Foundation
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `CopyStanding.swift` | What a copy stands on, answered once for the monthly copy, Doctor, the app's readings and the page: local integrity apart from upload of the folder record and every required receipt and archive |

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
    var failures: [URL: String] = [:]

    public var isSound: Bool {
        switch reading {
        case .inCloud, .sending, .onThisMac: true
        case .missing, .unreadable, .unknown: false
        }
    }

    public var isUnknown: Bool { reading == .unknown }

    public var words: String {
        if let first = failures.keys.min(by: { $0.path < $1.path }), let why = failures[first] {
            return "saved here, but iCloud couldn’t take \(first.lastPathComponent). " + why
        }
        return switch reading {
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
        var failures: [URL: String] = [:]
        func uploaded(_ url: URL) -> Bool {
            do {
                switch try CloudFiles.sending(url) {
                case .sent: return true
                case .waiting: break
                case .failed(let why): failures[url] = why
                }
            } catch { failures[url] = error.localizedDescription }
            return false
        }
        var verified = true
        var onDisk = true
        for name in parts {
            let folder = copy.place.folder.appendingPathComponent(name, isDirectory: true)
            let archive = folder.appendingPathComponent(CopyReceipt.archiveName)
            do {
                guard try CopyFiles.isFolder(folder), let info = try CopyFiles.entry(archive) else {
                    missing.append(name)
                    continue
                }
                guard info.st_mode & S_IFMT == S_IFREG else { return answer(.unreadable("\(name) is not a file")) }
                if info.st_flags & UInt32(SF_DATALESS) != 0 { onDisk = false }
                guard let receipt = try Self.receipt(in: folder) else {
                    if try CopyFiles.exists(folder.appendingPathComponent(CopyReceipt.filename)) { unknown = true } else { missing.append(name) }
                    continue
                }
                if name == copy.url.lastPathComponent, receipt != copy.receipt { return answer(.unreadable("its record changed")) }
                guard info.st_size == receipt.sizeBytes else { return answer(.unreadable("\(name) is not the size its record says")) }
                switch try isVerified(archive, receipt: receipt, checking: checking) {
                case false?: return answer(.unreadable("the bytes of \(name) are not the ones I wrote"))
                case nil:
                    if checking, info.st_flags & UInt32(SF_DATALESS) == 0 { return answer(.unreadable("\(name) changed during verification")) }
                    verified = false
                case true?: break
                }
                guard copy.place.cloud else { continue }
                let sent = uploaded(archive)
                let recorded = uploaded(folder.appendingPathComponent(CopyReceipt.filename))
                if !sent || !recorded { waiting += 1 }
            } catch { return answer(.unreadable("\(name): \(error.localizedDescription)")) }
        }
        if !missing.isEmpty { return answer(.missing(missing)) }
        guard !unknown else { return answer(.unknown) }
        guard copy.place.cloud else { return answer(.onThisMac, verified, onDisk: onDisk) }
        if copy.place.folder.path != CopyPlace.cloudParent().path {
            let about = copy.place.folder.appendingPathComponent(CopyAbout.filename)
            if !uploaded(about) { waiting = max(1, waiting) }
        }
        var standing = answer(waiting == 0 ? .inCloud : .sending(left: waiting), verified, onDisk: onDisk)
        standing.failures = failures
        return standing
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
