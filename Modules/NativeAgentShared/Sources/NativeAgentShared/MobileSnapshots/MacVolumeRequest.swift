// Blueprint: | `MacVolumeRequest.swift` | Absolute Mac output volume percentage bounds and range text |

public enum MacVolumeRequest {
    public static let percentRange = 0...100
    public static let boundsText = "\(percentRange.lowerBound)–\(percentRange.upperBound)"
    public static let percentLimitsText = "\(percentRange.lowerBound)% and \(percentRange.upperBound)%"
}
