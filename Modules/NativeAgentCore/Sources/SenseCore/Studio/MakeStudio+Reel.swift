import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MakeStudio+Reel.swift` | A film among the pieces: the file each of its takes stands at now, its places as rows with their times, its one video written when it leaves and used again while its places and takes are the same, and the sentence that says how far it is |

extension MakeStudio {
    public static func takes(of file: URL) -> [String: URL] {
        let root = file.deletingLastPathComponent().deletingLastPathComponent()
        guard file.pathExtension.lowercased() == Reel.type, root.lastPathComponent == "make",
              let reel = try? Reel(String(contentsOf: file, encoding: .utf8)) else { return [:] }
        return MakeStudio(dataRoot: root.deletingLastPathComponent()).takes(reel)
    }

    public func takes(_ reel: Reel) -> [String: URL] {
        resolvedTakes(reel).mapValues { $0.file }
    }

    private func resolvedTakes(_ reel: Reel) -> [String: (version: Version, file: URL)] {
        var stand: [String: (version: Version, file: URL)] = [:]
        for take in reel.takes { stand[take.address] = try? pointed(take.address) }
        return stand
    }

    public func takeFolders(of file: URL) -> [URL] {
        guard file.pathExtension.lowercased() == Reel.type, let reel = try? Reel(String(contentsOf: file, encoding: .utf8)) else { return [] }
        let folders = Set(reel.takes.map(\.ref).filter(Self.isRef)).sorted().map(folder)
        let stand = folders.filter { FileManager.default.fileExists(atPath: $0.path) }
        return stand.count == folders.count ? stand : stand + [root]
    }

    public func place(at moment: Double, in file: URL) -> [(label: String, value: String?)] {
        guard file.pathExtension.lowercased() == Reel.type, let place = (try? Reel(String(contentsOf: file, encoding: .utf8)))?.place(at: moment) else { return [] }
        var said: [(label: String, value: String?)] = [("moment in the film", Reel.clock(moment)), ("place", place.id), ("its words", place.words)]
        guard let take = place.take else { return said }
        if let stands = try? pointed(take.address) {
            said.append(("its take", "\(take.ref), version \(stands.version.n)"))
            said.append(("moment in the take", Reel.clock(moment - place.at + place.begins)))
        } else { said.append(("its take, missing", take.address)) }
        return said
    }

    public func leaving(_ meta: Meta, _ version: Version) async throws -> URL {
        let file = try checkedFile(meta.ref, version)
        return Self.fileType(file) == Reel.type ? try await film(meta, version) : file
    }

    @concurrent package func film(_ meta: Meta, _ version: Version) async throws -> URL {
        let reel = try Reel(String(contentsOf: checkedFile(meta.ref, version), encoding: .utf8))
        let resolved = resolvedTakes(reel), takes = resolved.mapValues { $0.file }
        let stand = takes.sorted { $0.key < $1.key }.map { address, file in
            let facts = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return "\(address) \(file.path) \(facts?.fileSize ?? 0) \(facts?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        let mark = SHA256Hex.of(Data(([reel.document.text] + stand).joined(separator: "\n").utf8)).prefix(16)
        let place = outFolder(meta.ref, version).appendingPathComponent("film-" + mark, isDirectory: true)
        let file = place.appendingPathComponent(FaceMakeVersion.fileName(name(meta), type: Reel.leavesAs))
        if FileManager.default.fileExists(atPath: file.path) { return file }
        let coming = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + Reel.leavesAs)
        defer { try? FileManager.default.removeItem(at: coming) }
        do { try await ReelFilm.made(reel, takes: takes, names: resolved.compactMapValues { $0.version.filename }).write(to: coming) }
        catch let empty as ReelFilm.Empty { throw Refusal(reason: "no_places", message: empty.localizedDescription + " Nothing was written.") }
        catch let unheard as ReelFilm.Unheard { throw Refusal(reason: "sound_missing", message: unheard.localizedDescription + " Nothing was written.") }
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        do { try FileManager.default.moveItem(at: coming, to: file) } catch CocoaError.fileWriteFileExists {}
        return file
    }

    func table(of reel: Reel) -> (rows: [String], columns: String, seconds: Double) {
        let stand = takes(reel), places = Dictionary(reel.places.map { ($0.id, $0) }) { first, _ in first }
        let sounds = Dictionary(reel.sounds.map { ($0.id, $0) }) { first, _ in first }
        func take(_ take: Reel.Take?) -> String {
            take.map { $0.address.dropFirst("piece:".count) + (stand[$0.address] == nil ? " missing" : "") } ?? ""
        }
        func some(_ number: Double, unless usual: Double) -> String { number == usual ? "" : Reel.length(number) }
        let rows = reel.document.elements.map { element in
            var cells = [element.id, element.type]
            if let place = places[element.id] {
                cells += [Reel.clock(place.at), Reel.length(place.seconds), place.words, take(place.take), some(place.begins, unless: 0), some(place.level, unless: 1)]
            } else if let sound = sounds[element.id] {
                cells += [Reel.clock(sound.at), sound.seconds.map(Reel.length) ?? "to its end", sound.words, take(sound.take), some(sound.begins, unless: 0),
                          some(sound.level, unless: 1)]
            }
            while cells.last?.isEmpty == true { cells.removeLast() }
            return cells.map { $0.split(whereSeparator: \.isNewline).joined(separator: " ") }.joined(separator: " | ")
        }
        return (rows, "id | type | at | seconds | text | piece | in | level", reel.seconds)
    }

    package struct Film: Sendable {
        package let ref: String
        package let work: String?
        package let created: String
        package let unanswered: Meta?
        let stands: String
        package var last: String?
        package var words: String { stands + (last.map { "; last: " + PartFace.oneLine($0, limit: 160) } ?? "") }
    }

    package func films() -> [Film] {
        ((try? shelfRefs()) ?? []).filter { left(in: $0).contains { $0.hasSuffix("." + Reel.type) } }.compactMap { ref in
            guard let meta = try? readMeta(ref), let newest = meta.versions.last, let reel = try? Reel(String(contentsOf: url(ref, newest), encoding: .utf8)) else { return nil }
            let places = reel.places, bare = places.count { $0.take == nil }
            let last = newest.changed ?? meta.versions.dropLast().last.flatMap { changed(ref, from: $0, to: newest) }
            let said = meta.said?.last.flatMap { said in
                NativeTimestampFormat.parseISO8601(said.at).flatMap { at in NativeTimestampFormat.parseISO8601(newest.created).map { at > $0 } } == true ? said : nil
            }
            return Film(ref: ref, work: meta.reason?.item, created: newest.created, unanswered: said.map { Meta(ref: ref, versions: [], said: [$0]) }, stands: "\(ref), \(places.count) place\(places.count == 1 ? "" : "s") in \(Reel.clock(reel.seconds)), "
                + (bare == 0 ? "each with its take" : "\(bare) still only words"), last: last)
        }
    }

    package var filmFolders: [URL] {
        guard let refs = try? shelfRefs() else { return [] }
        return [root] + refs.filter { ref in
            let names = left(in: ref)
            return names.contains { $0.hasSuffix("." + Reel.type) } || !names.contains("meta.json")
        }.map(folder)
    }

    private func left(in ref: String) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder(ref).path)) ?? [] }
}
