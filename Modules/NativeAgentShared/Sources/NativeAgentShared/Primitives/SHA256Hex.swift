import CryptoKit
import Foundation
// Blueprint: | `SHA256Hex.swift` | `SHA256Hex`: lowercase hexadecimal SHA-256 of bytes or UTF-8 text, and of any bytes already in hand, such as a digest or its prefix |

public enum SHA256Hex {
    public static func of(_ data: Data) -> String {
        encode(SHA256.hash(data: data))
    }

    public static func encode(_ source: some Sequence<UInt8>) -> String {
        let digits: InlineArray<16, UInt8> = [48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 97, 98, 99, 100, 101, 102]
        var bytes: [UInt8] = []
        bytes.reserveCapacity(2 * SHA256.Digest.byteCount)
        for byte in source {
            bytes.append(digits[Int(byte >> 4)])
            bytes.append(digits[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func of(utf8 text: String, prefixBytes: Int) -> String {
        encode(SHA256.hash(data: Data(text.utf8)).prefix(prefixBytes))
    }

    public static func of(utf8 text: String) -> String {
        of(Data(text.utf8))
    }
}
