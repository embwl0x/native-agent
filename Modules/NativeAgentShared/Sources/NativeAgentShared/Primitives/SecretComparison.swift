// Blueprint: | `SecretComparison.swift` | Compare exact UTF-8 bytes across the longer input for credentials and signatures |

public enum SecretComparison {
    public static func equal(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        let aCount = aBytes.count
        let bCount = bBytes.count
        var diff: UInt8 = (aCount == bCount) ? 0 : 1
        let limit = max(aCount, bCount, 1)
        for i in 0..<limit {
            let av = i < aCount ? aBytes[i] : 0
            let bv = i < bCount ? bBytes[i] : 0
            diff |= av ^ bv
        }
        return diff == 0
    }
}
