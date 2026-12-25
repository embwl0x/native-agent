import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFaces+Sight.swift` | Which pages a window reader holds on screen now (a reader reading a page ahead of the pointer's click is fed but never counted as seeing it, one that shows only a page's title holds it without seeing it), told to the one owner that asks when a page comes into or leaves sight, and the feeder an agent's own page's notebook passes through before its face reads it |

extension PartFaces {
    public func seen(_ page: String) -> Bool { viewers.values.contains { $0.visible.contains(page) } }

    func held(_ page: String) -> Bool { viewers.values.contains { $0.pages.contains(page) } }

    public func sees(_ told: @escaping @Sendable (String) async -> Void) { sight = told }

    public func feeds(_ feeder: @escaping @Sendable (String, JSONValue) async throws -> JSONValue) { fed = feeder }

    func view(_ page: String, reader: UUID, renderer: UUID, titleOnly: Bool, seen: Bool) {
        viewers[reader, default: Viewer(renderer: renderer)].pages.insert(page)
        guard seen, !titleOnly else { return }
        let before = self.seen(page)
        viewers[reader]?.visible.insert(page)
        if !before { tell(page) }
    }

    public func setSeen(_ visible: Bool, reader: UUID, renderer: UUID) async -> Bool {
        guard let viewer = viewers[reader], viewer.renderer == renderer, let page = viewer.page else { return false }
        guard viewer.visible.contains(page) != visible else { return true }
        if visible {
            view(page, reader: reader, renderer: renderer, titleOnly: false, seen: true)
            await readOpening(page: page)
            if viewers[reader]?.visible.contains(page) == true, !Task.isCancelled { await look(page: page) }
        } else {
            viewers[reader]?.visible.remove(page)
            if !seen(page) { tell(page) }
        }
        return true
    }

    func unview(_ readers: [UUID]) {
        var pages: Set<String> = []
        for reader in readers { pages.formUnion(viewers.removeValue(forKey: reader)?.visible ?? []) }
        for page in pages where !seen(page) { tell(page) }
    }

    private func tell(_ page: String) {
        guard let sight else { return }
        Task { await sight(page) }
    }
}
