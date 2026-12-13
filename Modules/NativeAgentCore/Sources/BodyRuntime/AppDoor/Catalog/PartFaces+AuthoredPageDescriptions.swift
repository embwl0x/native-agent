import SenseCore
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `PartFaces+AuthoredPageDescriptions.swift` | Declared authored pages for discovery |

extension PartFaces {
    func authoredPageCatalog() -> (catalog: PartFaceCatalog?, failure: PartCallError?) {
        guard let catalog else {
            return (nil, .init(code: "page_inventory_pending", message: "Waiting on the authored-page inventory; read the pages again after it arrives."))
        }
        return (catalog, catalog.failure)
    }

    public func authoredPageDescriptions() throws -> [QuietToolPage] {
        let inventory = authoredPageInventory()
        if let failure = inventory.failure { throw failure }
        return inventory.pages
    }

    public func authoredPageInventory(named name: String? = nil) -> (page: QuietToolPage?, pages: [QuietToolPage], failure: ToolFailureError?) {
        let reading = authoredPageCatalog()
        let failure = reading.failure.map { ToolFailureError($0.message, effects: .none, code: $0.code) }
        guard let catalog = reading.catalog else { return (nil, [], failure) }
        if let name, catalog.claims[name] != nil {
            return (QuietToolPage.descriptions(catalog, ids: [name]) { snapshots[$0] }.first, [], failure)
        }
        if let failure { return (nil, [], failure) }
        return (nil, QuietToolPage.descriptions(catalog, ids: Set(catalog.claims.keys)) { snapshots[$0] }, nil)
    }
}
