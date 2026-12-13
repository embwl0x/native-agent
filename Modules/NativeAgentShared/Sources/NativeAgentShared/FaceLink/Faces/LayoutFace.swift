// Blueprint: | `LayoutFace.swift` | Checked shell layout and active profile |

public struct LayoutFace: FaceValue {
    public var availability: SurfaceLayoutAvailability
    public init(availability: SurfaceLayoutAvailability) { self.availability = availability }

    public func contentNames(_ surface: String, profile: String?) -> [String] {
        availability.contentNames(surface, profile: profile)
    }
}
