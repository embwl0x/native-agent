import NativeAgentShared
import Foundation
import NativeAgentCore
// Blueprint: | `VisionHandles.swift` | Quantized OCR text-region identity for vision handles |

public enum VisionHandles {
    public static let positionBuckets = 16

    public static func quantize(_ value: Double, over extent: Double) -> Int {
        guard extent > 0 else { return 0 }
        let fraction = min(0.999, max(0, value / extent))
        return Int(fraction * Double(positionBuckets))
    }

    public static let labelKeyLetters = 6
    public static let labelKeyDigits = 6

    public static func labelKey(_ label: String?) -> String {
        guard let label, !label.isEmpty else { return "" }
        let lowered = label.lowercased()
        let letters = lowered.filter { $0.isLetter }.prefix(labelKeyLetters)
        let digits = lowered.filter { $0.isNumber }.prefix(labelKeyDigits)
        return "\(letters)#\(digits)"
    }

    public static func fingerprint(
        roleGuess: String,
        label: String?,
        rect: VisionRect,
        imageSize: VisionSize
    ) -> String {
        let qx = quantize(rect.centerX, over: imageSize.width)
        let qy = quantize(rect.centerY, over: imageSize.height)
        return "vision>\(roleGuess)/\(labelKey(label))/\(qx):\(qy)"
    }

    public static func token(fingerprint: String) -> String {
        MacLookHandle.base36(StableHash.fnv1a64(fingerprint), length: MacLookHandle.tokenLength)
    }

}
