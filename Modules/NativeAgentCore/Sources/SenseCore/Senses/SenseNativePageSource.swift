// Blueprint: | `SenseNativePageSource.swift` | Native sense pages source port |

public protocol SenseNativePageSource: SenseSourceProvider {
    func page(for corner: SenseCorner, address: String?, operation: SenseReadOperation) async throws -> NativePage
}
