import Foundation
// Blueprint: | `JSONDecoder+TrustBackup.swift` | Trust backup timestamp decoding. |

extension JSONDecoder {
    public static var nativeAgent: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
