import Foundation
import PersistenceCore
// Blueprint: | `ProviderWire+JSON.swift` | Checked provider JSON and shared tool-result encoding |

/// Retained calls and catalog schemas must carry the object that was recorded. The provider codecs share this boundary rather than inventing empty objects.
func checkedProviderJSONObject(_ data: Data, owner: String) throws -> [String: Any] {
    guard String(data: data, encoding: .utf8) != nil,
          let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw LLMError.providerError(message: "\(owner) is not a UTF-8 JSON object. Repair the recorded call or tool catalog before sending it.")
    }
    return object
}

func checkedProviderJSONText(_ data: Data, owner: String) throws -> String {
    _ = try checkedProviderJSONObject(data, owner: owner)
    guard let text = String(data: data, encoding: .utf8) else {
        throw LLMError.providerError(message: "\(owner) is not UTF-8")
    }
    return text
}

package func providerToolResultContent(_ content: String, isError: Bool) -> String {
    guard isError else { return content }
    return jsonToolResultContent(content, isError: true)
}

package func markerToolResultContent(_ content: String, isError: Bool) -> String {
    jsonToolResultContent(content, isError: isError)
        .replacingOccurrences(of: "<", with: #"\u003c"#)
}

private func jsonToolResultContent(_ content: String, isError: Bool) -> String {
    let flag = "tool_result_is_error"
    let prefix = "{\"\(flag)\":true"
    if case .object(let fields)? = try? JSONValue.parse(Data(content.utf8)) {
        let object = content.hasPrefix("\u{feff}") ? String(content.dropFirst()) : content
        guard isError else { return object }
        if fields[flag] != nil {
            return prefix + ",\"result\":" + object + "}"
        }
        let fieldsAndClose = object.drop(while: \.isWhitespace).dropFirst()
        return prefix + (fields.isEmpty ? "" : ",") + String(fieldsAndClose)
    }
    var encoded = isError ? prefix + ",\"error\":" : ""
    JSONValue.encodeString(content, into: &encoded)
    return isError ? encoded + "}" : encoded
}
