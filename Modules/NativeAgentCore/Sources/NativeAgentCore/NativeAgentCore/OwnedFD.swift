import Darwin
// Blueprint: | `OwnedFD.swift` | Own and close a file descriptor |

package struct OwnedFD: ~Copyable, Sendable {
    package let raw: Int32
    package init?(raw: Int32) {
        guard raw >= 0 else { return nil }
        self.raw = raw
    }
    deinit { _ = Darwin.close(raw) }
}
