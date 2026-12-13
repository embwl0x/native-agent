import PersistenceCore
// Blueprint: | `InnerStateArgs.swift` | Declared arguments for `InnerStateArgs` |

struct InnerStateArgs: DoorArgs {
    static let windowHoursField = DoorFieldDescriptor.number("window_hours",
            """
                How many hours of felt moments to include. 1–168; out-of-range values clamp, and the result says so: \
                window_hours_requested, window_hours_applied and a note naming the cap. Default 6.
                """
        )
    static let detailField = DoorFieldDescriptor.choice("detail",
            ["compact", "full"],
            """
                compact (default) is the short read: the fingerprint, mood, disposition, body words, and the strongest few of each \
                list. full returns every bounded list at its cap.
                """
        )
    static let doorFields: [DoorFieldDescriptor] = [windowHoursField, detailField]
    let windowHours: Double?
    let detail: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        windowHours = try door.number(Self.windowHoursField)
        detail = try door.string(Self.detailField)
    }
}
