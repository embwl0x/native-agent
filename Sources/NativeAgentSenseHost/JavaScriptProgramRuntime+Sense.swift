import Foundation
import JavaScriptCore
import SenseCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `JavaScriptProgramRuntime+Sense.swift` | JavaScript sense callbacks and source material conversion |

extension JavaScriptProgramRuntime {
    func senseCall(_ type: String, fields: JSValue, in context: JSContext) throws -> JSValueRef? {
        func payload() throws -> Data {
            let data = try unsafe jsonBytes(fields.jsValueRef, context: context)
            guard data.count <= SenseWire.callbackBytes else { throw failure("output_limit", "Sense API call exceeds the 2 MiB JSON limit.") }
            return data
        }
        func header() -> [String: Any] {
            callID += 1
            return ["id": id, "callID": callID, "type": type]
        }
        guard let record else { throw failure("bad_output", "Sense call has no bound record.") }
        if type == SenseWire.progress {
            let field = fields.objectForKeyedSubscript("n")
            let n: Double? = field?.isNull == true ? nil : (field?.isNumber == true ? field?.toDouble() : .nan)
            callID += 1
            if let mark = try entryProgress.advance(to: n) { try progress.record(mark: mark) }
        } else if type == SenseWire.log {
            guard let field = fields.objectForKeyedSubscript("text"), field.isString, let text = field.toString() else {
                throw failure("bad_output", "Sense log requires text.")
            }
            guard logBytes + text.utf8.count <= SenseWire.logBytes else {
                _ = try payload()
                throw failure("bad_output", "Sense logs exceed 2 KiB.")
            }
            var body = header()
            body["text"] = text
            logBytes += text.utf8.count
            try io.send(body)
        } else if let call = SenseWire.Callback(rawValue: type), call.needsPayload {
            let data = try payload()
            guard call != .act || entryType == "act" else {
                throw failure("bad_output", "Sense actions are allowed only while answering an act request.")
            }
            let result = try exchange(header(), replyType: call.reply.rawValue, payload: data)
            if call.reply.carriesJSON { return try unsafe replyJSON(result, in: context).jsValueRef }
            if call == .publish { published = true }
            if call != .present { try progress.record() }
        } else if type == SenseWire.Callback.sourceWatch.rawValue {
            guard record.mode == .live else { throw failure("bad_output", "Only live senses can subscribe.") }
            var body = header()
            body["corner"] = record.corner.key
            guard try exchange(body, replyType: SenseWire.Reply.source.rawValue)["subscribed"] as? Bool == true else {
                throw failure("source_unavailable", "Sense source subscription was not acknowledged.")
            }
            subscribed = true
        } else if type == SenseWire.Callback.sourceRead.rawValue {
            let target = fields.objectForKeyedSubscript("address")
            let requested: String?
            if target?.isNull == true { requested = address }
            else if target?.isString == true, let text = target?.toString() {
                _ = try payload()
                requested = text
            } else {
                let value = try JSONValue.parse(payload()).objectValue?["address"]
                guard value == .null || value?.stringValue != nil else { throw failure("bad_output", "Sense source address must be a string or null.") }
                requested = value?.stringValue ?? address
            }
            var body = header()
            let value: JSValue
            if let supplied = initialMaterial, requested == address {
                if supplied.isFile, supplied.bytes == nil {
                    body["type"] = SenseWire.Callback.sourceCopy.rawValue
                    value = try sourceReply(body, in: context)
                } else {
                    value = try materialValue(supplied, in: context)
                    initialMaterial?.bytes = nil
                }
                if entryProgress.read(address: requested) {
                    try io.send(["id": id, "type": SenseWire.progress, "readAddress": requested.map { $0 as Any } ?? NSNull()])
                    try progress.record()
                }
            } else {
                body["corner"] = record.corner.key
                body["address"] = requested.map { $0 as Any } ?? NSNull()
                value = try sourceReply(body, in: context)
                if entryProgress.read(address: requested) { try progress.record() }
            }
            return unsafe value.jsValueRef
        } else { throw failure("bad_output", "Unknown sense API call.") }
        return unsafe JSValueMakeNull(context.jsGlobalContextRef)
    }

    private func sourceReply(_ body: [String: Any], in context: JSContext) throws -> JSValue {
        let reply = try exchange(body, replyType: SenseWire.Reply.source.rawValue)
        if let material = reply["material"] as? [String: Any], material["kind"] as? String == "file" {
            return try materialValue(checkedMaterial(material), in: context)
        }
        let result = try replyJSON(reply, in: context)
        switch result.objectForKeyedSubscript("kind")?.toString() {
        case "text" where result.objectForKeyedSubscript("text")?.isString == true,
             "accessibility" where result.hasProperty("tree"), "page" where result.hasProperty("snapshot"):
            return result
        default: throw failure("bad_input", "Invalid sense material.")
        }
    }

    private func materialValue(_ material: Material, in context: JSContext) throws -> JSValue {
        let result = try jsonValue(material.json, in: context)
        if let bytes = material.bytes {
            let array = try unsafe typed(bytes, context.jsGlobalContextRef)
            result.setValue(unsafe JSValue(jsValueRef: array, in: context), forProperty: "data")
        }
        return result
    }

    func checkedMaterial(_ material: [String: Any]) throws -> Material {
        switch material["kind"] as? String {
        case "file":
            guard material["path"] is String, let count = material["bytes"] as? Int, count >= 0, count <= SenseMaterial.maximumFileBytes,
                  let bytes = material["data"] as? NSMutableData, bytes.length == count else {
                throw failure("bad_input", "File material requires its binary attachment (at most 16 MiB).")
            }
        case "text": guard material["text"] is String else { throw failure("bad_input", "Text material requires text.") }
        case "accessibility": guard material["tree"] != nil else { throw failure("bad_input", "Accessibility material requires tree.") }
        case "page": guard material["snapshot"] != nil else { throw failure("bad_input", "Page material requires snapshot.") }
        default: throw failure("bad_input", "Unknown sense material kind.")
        }
        var fields = material
        let bytes = fields["data"] as? NSMutableData
        if bytes != nil { fields["data"] = NSNull() }
        return Material(json: try PlugFrame.json(JSONValue(fromFoundation: fields)), isFile: bytes != nil, bytes: bytes)
    }
}
