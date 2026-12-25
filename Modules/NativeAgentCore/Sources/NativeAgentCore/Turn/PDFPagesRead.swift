import Synchronization
// Blueprint: | `PDFPagesRead.swift` | One reading per verified PDF version and page in a turn, including partial text and the reason for a gap |

package final class PDFPagesRead: TurnPart, Sendable {
    package static let unset: PDFPagesRead? = nil

    package struct Page: Sendable, Equatable {
        package var text: String
        package var source: String
        package var gap: String?
        package var usedVision: Bool
        package var picturesWait = false

        package init(_ text: String, source: String, gap: String? = nil, usedVision: Bool = false) {
            self.text = text
            self.source = source
            self.gap = gap
            self.usedVision = usedVision
        }
    }

    private struct Key: Hashable {
        let version: String
        let number: Int
    }

    private final class Slot: Sendable {
        let page = Mutex<Page?>(nil)
    }

    private let slots = Mutex<[Key: Slot]>([:])

    package func take(_ other: PDFPagesRead) {
        let held = other.slots.withLock { $0 }
        slots.withLock { $0.merge(held) { mine, _ in mine } }
    }

    package func page(version: String, number: Int, read: () -> Page?) -> Page? {
        let key = Key(version: version, number: number)
        let slot = slots.withLock { entries in
            if let slot = entries[key] { return slot }
            let slot = Slot()
            entries[key] = slot
            return slot
        }
        return slot.page.withLock { page in
            if let page { return page }
            guard !Task.isCancelled, let fresh = read(), !Task.isCancelled else { return nil }
            if !fresh.picturesWait { page = fresh }
            return fresh
        }
    }
}
