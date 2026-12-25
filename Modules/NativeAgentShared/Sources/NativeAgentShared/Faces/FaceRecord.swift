import CoreGraphics
import Foundation
import Observation
// Blueprint: | `FaceRecord.swift` | `FaceRecord`: where the user was on one page, kept by the sessions of the window for every page and item it has shown, however long ago (`FaceRecords`), so it outlives the page's session and its drawing: the row or block at the top and how far into it, or past its end (`FacePlace`), the item opened beside the list, the row last chosen, what last had the keyboard (a row, its control, one of its buttons, or Find), the filter, the folds opened (each observed by itself, the ones that change which rows are drawn also as a set), and the place Find started from |

struct FacePlace: Equatable, Sendable {
    static let space = "face.page"
    let item: FaceItemID
    private let into: CGFloat
    private let past: CGFloat

    init(item: FaceItemID, at line: CGFloat, in frame: CGRect) {
        self.item = item
        into = min(line - frame.minY, frame.height)
        past = max(0, line - frame.maxY)
    }

    func line(in frame: CGRect) -> CGFloat { frame.minY + min(into, frame.height) + past }
}

enum FaceFold: Hashable, Sendable {
    case section(String), more(String), row(FaceItemID), detail(FaceItemID)

    var section: String {
        switch self {
        case .section(let id), .more(let id): id
        case .row(let item), .detail(let item): item.section
        }
    }
}

@MainActor @Observable final class FaceRecord {
    @ObservationIgnored var scrollAnchor: FaceItemID?
    @ObservationIgnored var place: FacePlace?
    @ObservationIgnored var before: FacePlace?
    @ObservationIgnored var selection: FaceItemID?
    @ObservationIgnored var focus: FaceFocus?
    var open: String?
    var filter = ""
    var showsFilter = false
    var asked = ""
    @ObservationIgnored let children = FaceRecords()
    @ObservationIgnored private var openFolds: Set<FaceFold> = []

    var folds: Set<FaceFold> {
        access(keyPath: \.folds)
        return openFolds
    }

    subscript(open fold: FaceFold) -> Bool {
        get {
            access(keyPath: \.[open: fold])
            return openFolds.contains(fold)
        }
        set {
            guard openFolds.contains(fold) != newValue else { return }
            withMutation(keyPath: \.[open: fold]) {
                if case .detail = fold { write(fold, newValue) }
                else { withMutation(keyPath: \.folds) { write(fold, newValue) } }
            }
        }
    }

    private func write(_ fold: FaceFold, _ open: Bool) {
        if open { openFolds.insert(fold) } else { openFolds.remove(fold) }
    }
}

@MainActor final class FaceRecords {
    private var held: [String: FaceRecord] = [:]

    func record(_ key: String) -> FaceRecord {
        if let record = held[key] { return record }
        let record = FaceRecord()
        held[key] = record
        return record
    }
}
