import Synchronization
import Foundation
import PersistenceCore
import NativeAgentCore
// Blueprint: | `SenseDoorViews.swift` | Retains scoped served views for follow-up reads, verification and invalidation |

/// Served-view lookup grants no authority: acts must recheck the registry version and pass every request through ordinary gates.
public final class SenseDoorViews: Sendable {
    public static let shared = SenseDoorViews()
    public struct View: Sendable {
        public let page: NativePage
        public let record: SenseRecord
        fileprivate let makeSource: @Sendable () -> any SenseSourceProvider
        public var source: any SenseSourceProvider { makeSource() }
        public let scope: String
        public let materialRef: String?
        public let readInput: [String: JSONValue]
        public let capturedMaterial: SenseMaterial?
        let growthCheck: @Sendable () -> String?
        public var growthRefusal: String? { growthCheck() }
        public let fullPage: NativePage?
    }
    private let views = Mutex<[View]>([])

    public var latest: [View] { views.withLock { $0 } }

    public static func placeIdentity(_ value: String) -> String {
        let path = URL(string: value).flatMap { $0.isFileURL ? $0.path : nil } ?? value
        return path.hasPrefix("/") ? URL(fileURLWithPath: path).standardizedFileURL.path : value
    }

    public func forget(senseID: String) {
        views.withLock { views in views.removeAll { $0.record.id == senseID } }
    }

    public func forget(corner: SenseCorner, scope: String) {
        views.withLock { views in views.removeAll { $0.page.corner == corner && $0.scope == scope } }
    }

    public func remember(_ page: NativePage, record: SenseRecord, source: any SenseSourceProvider, scope: String,
                         materialRef: String?, readInput: [String: JSONValue], capturedMaterial: SenseMaterial? = nil,
                         fullPage: NativePage? = nil, growthCheck: (@Sendable () -> String?)? = nil, turn: Turn?) {
        let turnCheck = CapabilityLifecycle.turnWriteCheck(turn)
        let source: any SenseSourceProvider = (source as? DoorSource)?.fresh() ?? source
        let makeSource: @Sendable () -> any SenseSourceProvider = {
            if let door = source as? DoorSource { return door.fresh() }
            return source
        }
        views.withLock { views in
            views.removeAll { $0.page.address == page.address && $0.record.id == record.id && $0.scope == scope }
            views.append(View(
                page: page,
                record: record,
                makeSource: makeSource,
                scope: scope,
                materialRef: materialRef,
                readInput: readInput,
                capturedMaterial: capturedMaterial,
                growthCheck: { turnCheck()?.message ?? growthCheck?() },
                fullPage: fullPage
            ))
            if views.count > 32 { views.removeFirst(views.count - 32) }
        }
    }
}
