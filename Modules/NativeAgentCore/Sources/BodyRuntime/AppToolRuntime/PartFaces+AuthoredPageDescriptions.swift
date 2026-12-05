import SenseCore
import NativeAgentShared
// Blueprint: | `PartFaces+AuthoredPageDescriptions.swift` | Declared authored pages for discovery |

extension PartFaces {
    public func authoredPageDescriptions() throws -> [QuietToolPage] {
        guard let catalog else {
            throw PartCallError(code: "page_inventory_pending", message: "Waiting on the authored-page inventory; read the pages again after it arrives.")
        }
        if let failure = catalog.failure { throw failure }
        return QuietToolPage.descriptions(catalog, ids: Set(catalog.claims.keys)) { snapshots[$0] }
    }
}
