import Foundation
import ImageIO
// Blueprint: | `PictureTaken.swift` | `PictureTaken`: when and where a picture was taken, read from its own bytes in the one shape a camera writes, laid back into a redrawn picture and said in one line |

public struct PictureTaken: Equatable, Sendable {
    public struct Place: Equatable, Sendable {
        public let latitude: Double
        public let longitude: Double
    }

    public let at: String?
    public let offset: String?
    public var place: Place?

    public init(at moment: Date) {
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.dateFormat = "yyyy:MM:dd HH:mm:ss"
        at = clock.string(from: moment)
        clock.dateFormat = "xxx"
        offset = clock.string(from: moment)
    }

    public init?(_ picture: Data) {
        guard let source = CGImageSourceCreateWithData(picture as CFData, nil),
              let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let gps = all[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
        at = (exif[kCGImagePropertyExifDateTimeOriginal] as? String)
            .flatMap { $0.wholeMatch(of: #/[0-9]{4}:[0-9]{2}:[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}/#) == nil ? nil : $0 }
        offset = (exif[kCGImagePropertyExifOffsetTimeOriginal] as? String)
            .flatMap { $0.wholeMatch(of: #/[+-][0-9]{2}:[0-9]{2}/#) == nil ? nil : $0 }
        if let latitude = gps[kCGImagePropertyGPSLatitude] as? Double, let longitude = gps[kCGImagePropertyGPSLongitude] as? Double,
           (0...90).contains(latitude), (0...180).contains(longitude) {
            place = Place(latitude: gps[kCGImagePropertyGPSLatitudeRef] as? String == "S" ? -latitude : latitude,
                          longitude: gps[kCGImagePropertyGPSLongitudeRef] as? String == "W" ? -longitude : longitude)
        }
        if at == nil, place == nil { return nil }
    }

    public var properties: [CFString: Any] {
        var all: [CFString: Any] = [:]
        if let at {
            var exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: at]
            exif[kCGImagePropertyExifOffsetTimeOriginal] = offset
            all[kCGImagePropertyExifDictionary] = exif
        }
        if let place {
            all[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: abs(place.latitude), kCGImagePropertyGPSLatitudeRef: place.latitude < 0 ? "S" : "N",
                kCGImagePropertyGPSLongitude: abs(place.longitude), kCGImagePropertyGPSLongitudeRef: place.longitude < 0 ? "W" : "E"
            ] as [CFString: Any]
        }
        return all
    }

    public var line: String {
        let when = at.map { at in
            let halves = at.split(separator: " ")
            return "\(halves[0].replacing(":", with: "-")) \(halves[1])\(offset.map { " " + $0 } ?? "")"
        }
        let spot = place.map { "at latitude \($0.latitude), longitude \($0.longitude)" }
        return "taken " + [when, spot].compactMap { $0 }.joined(separator: " ")
    }
}
