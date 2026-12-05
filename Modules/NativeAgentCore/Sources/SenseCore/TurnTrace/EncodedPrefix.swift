import Foundation
// Blueprint: | `EncodedPrefix.swift` | Fits the largest encodable prefix under a byte budget |

public enum EncodedPrefix {
    /// Measures the caller's complete envelope; encoded size grows with the prefix.
    public static func largestPrefix(count: Int, maximumEncodedBytes: Int,
                                     encode: (Int) throws -> Data) throws -> (data: Data, included: Int) {
        let fullData = try encode(count)
        guard fullData.count > maximumEncodedBytes else { return (fullData, count) }
        var low = 0, high = count - 1
        var bestData = try encode(0)
        var bestCount = 0
        while low <= high {
            let midpoint = low + (high - low) / 2
            let data = try encode(midpoint)
            if data.count <= maximumEncodedBytes {
                bestData = data
                bestCount = midpoint
                low = midpoint + 1
            } else {
                high = midpoint - 1
            }
        }
        return (bestData, bestCount)
    }
}
