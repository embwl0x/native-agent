// Blueprint: | `MacScreenCaptureWindowSelection.swift` | Exact captured window identity selection |

enum MacScreenCaptureWindowSelection {
    static func selectedID(
        windows: [(id: UInt32, pid: Int32, frame: MacAXFrame)],
        requested: MacAXWindowIdentity
    ) -> UInt32? {
        guard let frame = requested.frame, frame.w > 0, frame.h > 0,
              [frame.x, frame.y, frame.w, frame.h].allSatisfy(\.isFinite) else { return nil }
        let matches = matching(windows: windows, requested: requested)
        return matches.count == 1 ? matches[0].id : nil
    }

    static func matching(windows: [(id: UInt32, pid: Int32, frame: MacAXFrame)], requested: MacAXWindowIdentity)
        -> [(id: UInt32, pid: Int32, frame: MacAXFrame)] {
        guard let frame = requested.frame else { return [] }
        return windows.filter { $0.pid == requested.pid && MacAXWindowIdentity.rectsMatch($0.frame, frame) }
    }
}
