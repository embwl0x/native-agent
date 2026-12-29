import Foundation
import JavaScriptCore
import SenseCore
import zlib
// Blueprint: | `JavaScriptProgramRuntime+Bytes.swift` | JavaScript text, typed bytes and compression operations |

extension JavaScriptProgramRuntime {
    func typed(_ bytes: NSMutableData, _ ctx: JSContextRef) throws(SenseFailure) -> JSObjectRef {
        if bytes.length == 0, let empty = unsafe JSObjectMakeTypedArray(ctx, kJSTypedArrayTypeUint8Array, 0, nil) { return unsafe empty }
        let owner = unsafe Unmanaged.passRetained(bytes).toOpaque()
        guard let array = unsafe JSObjectMakeTypedArrayWithBytesNoCopy(ctx, kJSTypedArrayTypeUint8Array, bytes.mutableBytes, bytes.length, {
            _, owner in if let owner = unsafe owner { unsafe Unmanaged<NSMutableData>.fromOpaque(owner).release() }
        }, owner, nil) else { throw failure("resource_limit", "Could not expose sense bytes.") }
        return unsafe array
    }

    func bytes(_ operation: String, count: Int, args: UnsafePointer<JSValueRef?>, in context: JSContext) throws(SenseFailure) -> JSValueRef? {
        let ctx: JSContextRef = unsafe context.jsGlobalContextRef
        let size = operation == "inflate" && count == 3 ? unsafe JSValueToNumber(ctx, args[2], nil) : 0
        guard let arg = unsafe args[1], unsafe JSValueGetTypedArrayType(ctx, arg, nil) == kJSTypedArrayTypeUint8Array,
              let view = unsafe JSValueToObject(ctx, arg, nil), let buffer = unsafe JSObjectGetTypedArrayBuffer(ctx, view, nil) else {
            throw failure("bad_input", "Expected a Uint8Array.")
        }
        let length = unsafe JSObjectGetTypedArrayByteLength(ctx, view, nil)
        let offset = unsafe JSObjectGetTypedArrayByteOffset(ctx, view, nil)
        guard length <= Int(UInt32.max) else { throw failure("input_limit", "Byte input is too large.") }
        let pointer = unsafe JSObjectGetArrayBufferBytesPtr(ctx, buffer, nil)?.advanced(by: offset)
        guard unsafe pointer != nil || length == 0 else { throw failure("bad_input", "Detached byte buffer.") }
        let input = unsafe UnsafeRawBufferPointer(start: pointer, count: length)
        switch operation {
        case "crc32":
            let crc = unsafe zlib.crc32(0, input.bindMemory(to: Bytef.self).baseAddress, uInt(length))
            return unsafe JSValueMakeNumber(ctx, Double(crc))
        case "inflate":
            if let failure = Self.memoryFailure() { throw failure }
            guard count == 3, let capacity = Int(exactly: size), (0...32 * 1024 * 1024).contains(capacity),
                  let output = NSMutableData(length: max(capacity, 1)) else { throw failure("bad_input", "Invalid inflate length.") }
            var stream = unsafe z_stream()
            guard unsafe inflateInit2_(&stream, -MAX_WBITS, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw failure("resource_limit", "Could not initialize inflate.")
            }
            defer { unsafe inflateEnd(&stream) }
            unsafe stream.next_in = pointer?.assumingMemoryBound(to: Bytef.self)
            unsafe stream.avail_in = uInt(length)
            unsafe stream.next_out = output.mutableBytes.assumingMemoryBound(to: Bytef.self)
            unsafe stream.avail_out = uInt(output.length)
            guard unsafe zlib.inflate(&stream, Z_FINISH) == Z_STREAM_END, unsafe stream.total_out == capacity, unsafe stream.avail_in == 0 else {
                throw failure("bad_input", "Invalid raw DEFLATE stream or length.")
            }
            output.length = capacity
            if let failure = Self.memoryFailure() { throw failure }
            return try unsafe typed(output, ctx)
        default:
            if operation == "text", input.count >= 2, unsafe (input[0] == 255 && input[1] == 254 || input[0] == 254 && input[1] == 255) {
                guard length % 2 == 0 else { throw failure("bad_input", "Truncated UTF-16.") }
                let little = unsafe input[0] == 255
                let units = stride(from: 2, to: length, by: 2).map { i in
                    unsafe UInt16(input[i + (little ? 0 : 1)]) | UInt16(input[i + (little ? 1 : 0)]) << 8
                }
                let js = units.withUnsafeBufferPointer { unsafe JSStringCreateWithCharacters($0.baseAddress, $0.count) }!
                defer { unsafe JSStringRelease(js) }
                return unsafe JSValueMakeString(ctx, js)
            }
            guard var text = unsafe String(bytes: input, encoding: .utf8) else { throw failure("bad_input", "Invalid UTF-8.") }
            if text.unicodeScalars.first?.value == 0xfeff { text.unicodeScalars.removeFirst() }
            return unsafe JSValue(object: text, in: context).jsValueRef
        }
    }
}
