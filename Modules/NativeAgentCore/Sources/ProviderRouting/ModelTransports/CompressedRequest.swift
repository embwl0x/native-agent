import CZstd
import Foundation
import NativeAgentCore
// Blueprint: | `CompressedRequest.swift` | Send a request body as zstd on a route whose provider reads it |

extension URLRequest {
    func zstdCompressed() throws -> URLRequest {
        guard let body = httpBody, !body.isEmpty else { return self }
        var packed = Data(count: ZSTD_compressBound(body.count))
        let size = unsafe packed.withUnsafeMutableBytes { to in
            unsafe body.withUnsafeBytes { from in
                unsafe ZSTD_compress(to.baseAddress, to.count, from.baseAddress, from.count, 3)
            }
        }
        guard ZSTD_isError(size) == 0 else {
            throw LLMError.underlying(message: "The request body could not be compressed. No request was sent.")
        }
        var request = self
        request.httpBody = packed.prefix(size)
        request.setValue("zstd", forHTTPHeaderField: "Content-Encoding")
        return request
    }
}
