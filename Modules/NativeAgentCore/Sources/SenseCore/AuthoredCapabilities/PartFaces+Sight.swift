import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFaces+Sight.swift` | Which pages a window reader holds on screen now (a reader reading a page ahead of the pointer's click is fed but never counted as seeing it), told to the one owner that asks when a page comes into or leaves sight, and the feeder an agent's own page's notebook passes through before its face reads it |

extension PartFaces {
    public func seen(_ page: String) -> Bool { viewers.values.contains { $0.pages.contains(page) } }

    public func sees(_ told: @escaping @Sendable (String) async -> Void) { sight = told }

    public func feeds(_ feeder: @escaping @Sendable (String, JSONValue) async throws -> JSONValue) { fed = feeder }

    func view(_ page: String, reader: UUID, renderer: UUID) {
        let before = seen(page)
        viewers[reader, default: (renderer: renderer, pages: [])].pages.insert(page)
        if !before { tell(page) }
    }

    func unview(_ readers: [UUID]) {
        var pages: Set<String> = []
        for reader in readers { pages.formUnion(viewers.removeValue(forKey: reader)?.pages ?? []) }
        for page in pages where !seen(page) { tell(page) }
    }

    private func tell(_ page: String) {
        guard let sight else { return }
        Task { await sight(page) }
    }
}
