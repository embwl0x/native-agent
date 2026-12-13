import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import Observation
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Sources.swift` | A pane's sources admitted where its face is published, never in the view: a file through the same fence attachments keep, reaching the Face as a read-only bookmark held per path; an http(s) address only where the door's own preview of browser.open_url, through the turn that showed the pane, says it would open with no card and no refusal, asked once per address per show (a pane restored with the HUD has no turn's door, so its addresses stay refused until it is shown again); a Make piece at its newest or named version (a picture past 64 MB refused), admitted again when the Make shelf's metadata moves; each refused source kept with its plain reason for the drawing and the agent's reading, and the live pages and movies held to their budget in this pane and across panes; a file refused in a pane view's own words |

extension ConversationPanes {
    func admitted(_ face: PartFace, in pane: Pane) async -> PartFace {
        let sources = face.sources
        guard !sources.isEmpty else { return face }
        if sources.contains(where: { $0.hasPrefix("piece:") }) { followPieces() }
        var seen: [String: PartFace.Seen] = [:]
        for src in sources.sorted() { seen[src] = await admit(src, in: pane) }
        let elsewhere = held.values.filter { $0.key != pane.key }.reduce(0) { $0 + ($1.published?.liveViews ?? 0) }
        return face.seeing(seen, page: pane.key, liveElsewhere: elsewhere)
    }

    private func followPieces() {
        guard !followingPieces else { return }
        followingPieces = true
        let root = dataRoot
        Task { @MainActor [self] in
            let shelf = NativeAgentEngine.forRoot(root).make
            shelf.start()
            Self.follow(shelf, self)
        }
    }

    @MainActor private static func follow(_ shelf: MakeStudio.Shelf, _ panes: ConversationPanes) {
        withObservationTracking { _ = shelf.allMetadata } onChange: {
            Task { @MainActor in
                follow(shelf, panes)
                await panes.piecesMoved()
            }
        }
    }

    private func piecesMoved() async {
        for pane in held.values where pane.published?.sources.contains(where: { $0.hasPrefix("piece:") }) == true {
            await publish(pane.key, readmit: true)
        }
    }

    private func admit(_ src: String, in pane: Pane) async -> PartFace.Seen {
        switch PartFace.Viewport.origin(src) {
        case .failure(let refusal): return .refusing(src, refusal.words)
        case .success(.file(let path)): return await file(path, in: pane)
        case .success(.remote(let url)):
            if let kept = held[pane.key]?.remotes[src] { return kept }
            let seen = await remote(url, src: src, in: pane)
            if held[pane.key]?.instanceID == pane.instanceID, held[pane.key]?.shown == pane.shown { held[pane.key]?.remotes[src] = seen }
            return seen
        case .success(.piece(let ref, let number)): return piece(ref, number, src: src, in: pane)
        }
    }

    private func file(_ path: String, in pane: Pane) async -> PartFace.Seen {
        let medium = PartFace.Viewport.medium(of: path, remote: false)
        let found: URL
        switch await SecurityCenter.fencedAttachment(path, dataRoot: dataRoot, turn: pane.turn) {
        case .success(let file): found = file
        case .failure(let refusal):
            return PartFace.Seen(medium: medium, name: (path as NSString).lastPathComponent, refused: Self.unshown(refusal, path))
        }
        let name = found.lastPathComponent
        let facts = try? found.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        if medium == "still", (facts?.fileSize ?? 0) > PartFace.Viewport.stillBytes {
            return PartFace.Seen(medium: medium, name: name, refused: "it is past the 64 MB a picture may be")
        }
        guard let grant = grant(found, in: pane) else {
            return PartFace.Seen(medium: medium, name: name, refused: "I could not hold the file to show it")
        }
        let stamp = facts?.contentModificationDate.map { String(Int64($0.timeIntervalSince1970 * 1000)) }
        return PartFace.Seen(medium: medium, name: name, grant: grant, version: stamp)
    }

    private static func unshown(_ refusal: SecurityCenter.AttachmentRefusal, _ path: String) -> String {
        switch refusal.reason {
        case "attachment_missing": "no file is at \(path)"
        case "path_not_allowed": "it lies in the app's protected data (tokens, pairing secrets, credentials, Trust policy), which a pane never shows"
        case "trust_mode_unreadable": "the saved Trust policy could not be read, so no file is shown; the user can check Trust"
        case "attachment_outside_workspace": "it is outside the Trust workspace folders, the same fence app files.read keeps; the user can "
            + "add its folder to the workspace roots in Trust"
        default: refusal.detail
        }
    }

    private func grant(_ file: URL, in pane: Pane) -> ResourceGrant? {
        if let kept = held[pane.key]?.grants[file.path] { return kept }
        guard let bookmark = try? file.bookmarkData() else { return nil }
        let grant = ResourceGrant(id: UUID(), name: file.lastPathComponent, bookmark: bookmark, writable: false)
        if held[pane.key]?.instanceID == pane.instanceID { held[pane.key]?.grants[file.path] = grant }
        return grant
    }

    private func remote(_ url: URL, src: String, in pane: Pane) async -> PartFace.Seen {
        let medium = PartFace.Viewport.medium(of: url.path, remote: true)
        let name = (url.host ?? "") + (url.path.count > 1 ? url.path : "")
        func refused(_ why: String) -> PartFace.Seen { PartFace.Seen(medium: medium, name: name, refused: why) }
        do {
            let valid = try BrowserActionRoutes.ValidBrowserURL(src)
            let asked = pane.preview != nil
            let preview: Door
            if let turned = pane.preview {
                preview = turned
            } else if pane.addresses.contains(src) {
                preview = { [tools] call in try await tools.pagePreview(call, envelope: .native("background:page-read")) }
            } else {
                return refused("no turn of the agent's admitted this address (the pane came back with the HUD); showing the pane again asks")
            }
            let answer = try await preview(PartFace.Call("browser.open", ["url": .string(valid.url.absoluteString)])).objectValue ?? [:]
            if answer["would_card"] == .bool(true) { return refused("the browser would ask the user before opening it") }
            guard answer["status"] == .string("preview"), answer["would_refuse"] == nil else {
                let detail = JSONValue.trimmedScalarTextOrEmpty(answer["detail"] ?? answer["reason"])
                return refused("the browser would not open it: " + detail.replacingOccurrences(of: " Nothing was done.", with: ""))
            }
            if asked, held[pane.key]?.instanceID == pane.instanceID, held[pane.key]?.shown == pane.shown,
               held[pane.key]?.addresses.insert(src).inserted == true, let now = held[pane.key] {
                remember(now)
            }
            return PartFace.Seen(medium: medium, name: name, url: valid.url.absoluteString)
        } catch {
            return refused(error.localizedDescription)
        }
    }

    private func piece(_ ref: String, _ number: Int?, src: String, in pane: Pane) -> PartFace.Seen {
        let studio = MakeStudio(dataRoot: dataRoot)
        guard let meta = try? studio.readMeta(ref), !meta.versions.isEmpty else {
            return .refusing(src, "Make holds no piece \(ref)")
        }
        guard let version = number.map({ n in meta.versions.first { $0.n == n } }) ?? meta.versions.last else {
            return .refusing(src, "piece \(ref) has no version \(number ?? 0)")
        }
        let file = studio.url(ref, version)
        let picture = MakeStudio.imageTypes.contains(file.pathExtension.lowercased())
        if picture, ((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) > PartFace.Viewport.stillBytes {
            return .refusing(src, "its picture is past the 64 MB a picture may be")
        }
        return PartFace.Seen(medium: "piece", name: version.filename ?? ref, grant: picture ? grant(file, in: pane) : nil, piece: ref,
                             version: String(version.n))
    }
}
