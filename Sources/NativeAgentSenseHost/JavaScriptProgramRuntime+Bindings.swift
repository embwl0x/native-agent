import CoreFoundation
import Foundation
import JavaScriptCore
import SenseCore
import NativeAgentCore
// Blueprint: | `JavaScriptProgramRuntime+Bindings.swift` | Host namespace resolution and native call dispatch |

extension JavaScriptProgramRuntime {
    func namespace(_ path: String, _ context: JSContext) -> JSValue {
        let pointer = unsafe Unmanaged.passRetained(Namespace(self, path)).toOpaque()
        return unsafe JSValue(jsValueRef: JSObjectMake(context.jsGlobalContextRef, namespaceClass, pointer), in: context)
    }

    private func actionNames(_ id: String) throws(SenseFailure) -> [String] {
        let space = String(id.prefix { $0 != "." })
        let names: [String]
        if let known = admittedNames[""] ?? admittedNames[space] { names = known }
        else {
            callID += 1
            let reply = try exchange(["id": self.id, "callID": callID, "type": "binding_names", "space": space], replyType: "binding_reply")
            guard let selected = reply["names"] as? [String] else { throw failure("bad_frame", "Missing action names.") }
            admittedNames[space] = selected
            names = selected
        }
        return names
    }

    func member(in path: String, named property: String, context: JSContext) throws -> JSValue? {
        func make(_ path: String, _ kind: String, _ id: String) throws -> JSValue {
            if let value = bindings[path] { return value }
            var arguments: [Any] = [kind, id]
            if kind != "primitive", kind != "door" { arguments.append(namespace(path, context)) }
            guard let factory = bindingFactory,
                  let value = factory.call(withArguments: arguments), !value.isUndefined else {
                throw failure("engine_start_failed", "Could not bind " + path + ".")
            }
            if kind != "primitive" { bindings[path] = value }
            return value
        }
        if path.isEmpty {
            switch property {
            case "app": return try make("app", "root", "")
            case "host" where program?.isPart == true: return try make("host", "host", "")
            default: return nil
            }
        }
        guard let operation = property.first, "*=?+".contains(operation) else { return nil }
        let key = String(property.dropFirst())
        let child = path + "." + key
        if path == "host" {
            let spaces = OwnedProgramRunner.hostPrimitiveNamespaces
            if operation == "*" {
                let doors = OwnedProgramRunner.hostDoorActions.map { String($0.prefix { $0 != "." }) }
                return JSValue(object: spaces.union(doors).sorted(), in: context)
            }
            return try make(child, spaces.contains(key) ? "primitives" : "doors", key)
        }
        if path.hasPrefix("host.") {
            let group = String(path.dropFirst(5)), id = group + "." + key
            if operation == "*" {
                let prefix = group + "."
                return JSValue(object: OwnedProgramRunner.hostDoorActions.filter { $0.hasPrefix(prefix) }.sorted().map { String($0.dropFirst(prefix.count)) }, in: context)
            }
            return try make(child, OwnedProgramRunner.hostPrimitiveNamespaces.contains(group) ? "primitive" : "door", id)
        }
        let id = String(child.dropFirst(4))
        let lookup = program?.kind == .script ? id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : id
        if operation == "*" {
            let prefix = lookup
            let names = try actionNames(String(prefix.dropLast()))
            var keys = path == "app" ? builtinNames : []
            for name in names where name.hasPrefix(prefix) {
                let suffix = String(name.dropFirst(prefix.count))
                keys.insert(suffix)
                if let dot = suffix.firstIndex(of: ".") { keys.insert(String(suffix[..<dot])) }
            }
            return JSValue(object: keys.sorted(), in: context)
        }
        if operation == "+" {
            if builtinNames.contains(key) { return try make("app." + key, "action", key) }
            return try make(child, path == "app" && !key.contains(".") ? "namespace" : "action", id)
        }
        let kind: String?
        if path == "app", builtinNames.contains(key) { kind = "action" }
        else {
            let names = try actionNames(lookup)
            kind = names.contains(lookup) ? "action" : names.contains(where: { $0.hasPrefix(lookup + ".") }) ? "namespace" : nil
        }
        if operation == "?" { return JSValue(bool: kind != nil, in: context) }
        guard let kind else { return JSValue(undefinedIn: context) }
        return try make(child, kind, id)
    }

    func installBridge(in context: JSContext) throws(SenseFailure) -> JSValue {
        var definition = unsafe kJSClassDefinitionEmpty
        let type = unsafe JSClassCreate(&definition)
        defer { unsafe JSClassRelease(type) }
        let owner = unsafe JSObjectMake(context.jsGlobalContextRef, type, Unmanaged.passUnretained(self).toOpaque())
        let function = unsafe JSObjectMakeFunctionWithCallback(context.jsGlobalContextRef, nil, Self.callback)
        guard let receiver = unsafe JSValue(jsValueRef: owner, in: context),
              let bound = unsafe JSValue(jsValueRef: function, in: context)?.invokeMethod("bind", withArguments: [receiver]) else {
            throw failure("engine_start_failed", "Could not bind the helper plug.")
        }
        return bound
    }

    func jsonBytes(_ value: JSValueRef?, context: JSContext) throws(SenseFailure) -> Data {
        var error: JSValueRef?
        guard let value = unsafe value, let string = unsafe JSValueCreateJSONString(context.jsGlobalContextRef, value, 0, &error) else {
            throw failure("bad_output", "The host argument has no JSON form.")
        }
        defer { unsafe JSStringRelease(string) }
        guard let text = unsafe JSStringCopyCFString(nil, string) else { throw failure("bad_output", "Unreadable JSON argument.") }
        return Data((text as String).utf8)
    }

    func invoke(_ type: String, count: Int, args: UnsafePointer<JSValueRef?>, in context: JSContext) throws -> JSValueRef? {
        let ctx: JSContextRef = unsafe context.jsGlobalContextRef
        try checkExecution()
        if type == "source_line", progress.kind != .sense { return unsafe JSValueMakeNumber(ctx, Double(callerLine(in: context))) }
        if type == "app_call", progress.kind != .sense {
            guard count == 4, let kind = unsafe JSValue(jsValueRef: args[1], in: context)?.toString(),
                  let action = unsafe JSValue(jsValueRef: args[2], in: context)?.toString(),
                  let json = unsafe JSValue(jsValueRef: args[3], in: context), json.isString,
                  let arguments = json.toString() else { throw failure("bad_output", "Invalid app call.") }
            let site = callLines?[action.isEmpty ? kind : action]
            let line = if let site, site > 0 { site } else { callerLine(in: context) }
            callID += 1
            let reply = try exchange(["type": type, "id": id, "callID": callID, "kind": kind, "action": action, "line": line],
                                     replyType: "host_reply", payload: Data(arguments.utf8))
            if kind != "state" { try progress.record() }
            return try unsafe replyJSON(reply, in: context).jsValueRef
        }
        if type == "script_log", progress.kind != .sense {
            guard let text = unsafe JSValue(jsValueRef: args[1], in: context)?.toString() else { throw failure("bad_output", "Invalid program log.") }
            if logBytes < OwnedProgramRunner.logLimit {
                var kept = ""
                for scalar in text.unicodeScalars {
                    let size = scalar.utf8.count
                    guard logBytes + size <= OwnedProgramRunner.logLimit else { break }
                    kept.unicodeScalars.append(scalar)
                    logBytes += size
                }
                callID += 1
                try io.send(["id": id, "callID": callID, "type": type, "text": kept])
            }
            return unsafe JSValueMakeUndefined(ctx)
        }
        guard progress.kind == .sense else { throw failure("bad_output", "Call outside program host profile.") }
        switch type {
        case "redact":
            guard let text = unsafe JSValue(jsValueRef: args[1], in: context)?.toString() else { throw failure("bad_output", "Missing text.") }
            return unsafe JSValue(object: ContextSecretContentPolicy.redactedFragment(text), in: context).jsValueRef
        case "utf8", "text", "inflate", "crc32":
            return try unsafe bytes(type, count: count, args: args, in: context)
        default:
            guard let fields = unsafe JSValue(jsValueRef: args[1], in: context), fields.isObject else {
                throw failure("bad_output", "Sense call requires a JSON object.")
            }
            return try unsafe senseCall(type, fields: fields, in: context)
        }
    }
}
