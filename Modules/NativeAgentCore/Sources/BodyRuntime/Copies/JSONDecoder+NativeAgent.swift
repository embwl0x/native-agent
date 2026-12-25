import Foundation
// Blueprint: | `JSONDecoder+NativeAgent.swift` | The one decoder for records whose dates are ISO 8601 |

extension JSONDecoder {
    public static var nativeAgent: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
