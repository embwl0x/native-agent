import Foundation
// Blueprint: | `URL+NativeRelativePath.swift` | A path inside the root, appended component by component |

extension URL {
    public func appendingNativeRelativePath(_ relativePath: String) -> URL {
        relativePath
            .split(separator: "/")
            .reduce(self) { partial, component in
                partial.appendingPathComponent(String(component))
            }
    }
}
