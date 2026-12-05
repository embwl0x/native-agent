// Blueprint: | `SenseNativePageSource.swift` | Native sense pages source port |

/// These ports avoid a dependency from Senses back into the door that consults it.
public protocol SenseNativePageSource: SenseSourceProvider {
    func page(for corner: SenseCorner, address: String?, operation: SenseReadOperation) async throws -> NativePage
}
