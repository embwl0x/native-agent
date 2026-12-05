import Foundation
// Blueprint: | `URL+NativeRelativePath.swift` | Component-wise relative URL paths for backup capture and validation. |

extension URL {
    public func appendingNativeRelativePath(_ relativePath: String) -> URL {
        relativePath
            .split(separator: "/")
            .reduce(self) { partial, component in
                partial.appendingPathComponent(String(component))
            }
    }
}
