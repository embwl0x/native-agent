// Blueprint: | `MacVolumeRequest.swift` | Mac output volume limits and mutually exclusive level and adjustment |

public enum MacVolumeRequest {
    public static func accepts(level: Bool, adjust: Bool) -> Bool { !level || !adjust }

    public static let percentRange = 0...100
    public static let boundsText = "\(percentRange.lowerBound)–\(percentRange.upperBound)"
    public static let percentLimitsText = "\(percentRange.lowerBound)% and \(percentRange.upperBound)%"
}
