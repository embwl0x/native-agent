import CryptoKit
import Foundation
// Blueprint: | `SHA256Hex.swift` | `SHA256Hex`: lowercase hexadecimal SHA-256 of bytes or UTF-8 text, and full or prefix rendering of an existing digest |

public enum SHA256Hex {
    public static func of(_ data: Data) -> String {
        encode(SHA256.hash(data: data))
    }

    public static func encode(_ digest: SHA256.Digest, prefixBytes: Int = SHA256.Digest.byteCount) -> String {
        let digits: InlineArray<16, UInt8> = [48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 97, 98, 99, 100, 101, 102]
        precondition((0...SHA256.Digest.byteCount).contains(prefixBytes))
        let length = 2 * prefixBytes
        var bytes: [UInt8] = []
        bytes.reserveCapacity(length)
        for byte in digest {
            if bytes.count == length { break }
            bytes.append(digits[Int(byte >> 4)])
            bytes.append(digits[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func of(utf8 text: String) -> String {
        of(Data(text.utf8))
    }
}
