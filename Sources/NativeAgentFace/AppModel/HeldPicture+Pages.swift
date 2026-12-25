import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `HeldPicture+Pages.swift` | Each page as it last stood, at rest (`PartFace.pictured`; Memories without the rows its search field stands for, `searchless`), kept as the user leaves it, read back off main, the newest as the window opens (`readPagesAhead`) and any other once as it is opened, held in memory (`HeldPages`), which is all a drawing looks in, and drawn while the body has not said what it holds now, which nothing read later replaces; a page kept for the user's own answers (`FaceFence`) is never kept here |

@MainActor @Observable
final class HeldPages {
    var faces: [String: PartFace?] = [:]
    @ObservationIgnored var reading: Set<String> = []
    @ObservationIgnored var kept: [String: String] = [:]
}

extension HeldPicture {
    private static let pagesAhead = 12

    func openedPage(_ page: String) {
        openPages.insert(page)
        guard let files, !FaceFence.keepsMain(page: page, item: nil, approvals: false) else { return }
        let url = files.paths.page(page)
        Task { await readPage(at: url) }
    }

    func leftPage(_ page: String) {
        keepPage(page)
        openPages.remove(page)
    }

    func keepPage(_ page: String) {
        guard let files, !FaceFence.keepsMain(page: page, item: nil, approvals: false),
              let snapshot = model?.face.slot(.page(page)).value(as: PartFaceSnapshot.self), snapshot.status == .ready else { return }
        let name = WindowPicture.name(page)
        if let revision = snapshot.pageRevision {
            guard pages.kept.updateValue(revision, forKey: name) != revision else { return }
        }
        let next = (page == "memories" ? snapshot.face?.searchless : snapshot.face)?.pictured
        guard pages.faces[name] != .some(next) else { return }
        pages.faces[name] = .some(next)
        put(next.map { HeldFiles.Change.value($0) } ?? .gone, at: files.paths.page(page))
    }

    func page(_ page: String) -> PartFace? {
        guard !FaceFence.keepsMain(page: page, item: nil, approvals: false) else { return nil }
        return pages.faces[WindowPicture.name(page)] ?? nil
    }

    func readPagesAhead() async {
        guard let files, !MemoryPressureSense.isShort else { return }
        for url in await files.newest(Self.pagesAhead, in: files.paths.pages) {
            guard !MemoryPressureSense.isShort else { return }
            await readPage(at: url)
        }
    }

    private func readPage(at url: URL) async {
        let name = url.deletingPathExtension().lastPathComponent
        guard let files, pages.faces[name] == nil, !isLive(name), pages.reading.insert(name).inserted else { return }
        let held = await files.reading(PartFace.self, at: url)
        pages.reading.remove(name)
        guard pages.faces[name] == nil, !isLive(name),
              !MemoryPressureSense.isShort || openPages.contains(where: { WindowPicture.name($0) == name }) else { return }
        pages.faces[name] = .some(held)
    }

    private func isLive(_ name: String) -> Bool {
        openPages.contains { WindowPicture.name($0) == name && model?.face.slot(.page($0)).value(as: PartFaceSnapshot.self) != nil }
    }
}
