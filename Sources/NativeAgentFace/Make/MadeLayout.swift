import CoreGraphics
import Foundation
import NativeAgentShared
// Blueprint: | `MadeLayout.swift` | `MadeLayout`: where every made piece hangs, worked out from its own shape before any picture is read: even rows that fill the width with nothing cropped, newest first, a day's name over the first piece of that day; and one such row for a strip, as many as fit, with the place left for the rest |

struct MadeLayout: Equatable {
    struct Tile: Identifiable, Equatable {
        let version: FaceMakeVersion
        let frame: CGRect
        var id: String { version.reference }
    }

    struct Day: Identifiable, Equatable {
        let id: String
        let words: String
        let frame: CGRect
    }

    static let gap: CGFloat = NativeAgentSpacing.sm
    static let dayHeight: CGFloat = 18
    static let stripHeight: CGFloat = 116
    static let moreWidth: CGFloat = 84

    private(set) var tiles: [Tile] = []
    private(set) var days: [Day] = []
    private(set) var height: CGFloat = 0
    private(set) var more: CGRect?

    init(wall pieces: [FaceMakeVersion], width: CGFloat, now: Date = Date()) {
        guard width > 0 else { return }
        let target = min(max(width * 0.34, 108), 216)
        var row: [FaceMakeVersion] = [], day: DateComponents?, top: CGFloat = 0

        var aspectSum: CGFloat = 0, natural = CGFloat.infinity

        func hang(_ height: CGFloat) {
            let starts = row.map { piece -> String? in
                guard let date = piece.date else { return nil }
                let its = Calendar.current.dateComponents([.year, .month, .day], from: date)
                defer { day = its }
                return its == day ? nil : Self.words(for: date, now: now)
            }
            if starts.contains(where: { $0 != nil }) { top += Self.dayHeight }
            var x: CGFloat = 0
            for (piece, start) in zip(row, starts) {
                let wide = Self.aspect(piece) * height
                tiles.append(Tile(version: piece, frame: CGRect(x: x, y: top, width: wide, height: height)))
                if let start {
                    days.append(Day(id: piece.reference, words: start, frame: CGRect(x: x, y: top - Self.dayHeight, width: max(wide, 60), height: Self.dayHeight)))
                }
                x += wide + Self.gap
            }
            top += height + Self.gap
            row = []
            aspectSum = 0
            natural = .infinity
        }

        for piece in pieces {
            let aspect = Self.aspect(piece)
            let with = (width - Self.gap * CGFloat(row.count)) / (aspectSum + aspect)
            if with <= 0 || (with < target && natural / target < target / with) { hang(natural) }
            natural = row.isEmpty ? width / aspect : with
            aspectSum += aspect
            row.append(piece)
            if natural <= target { hang(natural) }
        }
        if !row.isEmpty { hang(min(target, natural)) }
        height = max(0, top - Self.gap)
    }

    init(strip pieces: [FaceMakeVersion], width: CGFloat) {
        guard width > 0 else { return }
        height = Self.stripHeight
        var x: CGFloat = 0
        for (index, piece) in pieces.enumerated() {
            let room = max(1, index == pieces.count - 1 ? width : width - Self.moreWidth - Self.gap)
            let aspect = Self.aspect(piece)
            if index > 0, x + aspect * Self.stripHeight > room { break }
            let tall = min(Self.stripHeight, room / aspect)
            tiles.append(Tile(version: piece, frame: CGRect(x: x, y: 0, width: aspect * tall, height: tall)))
            x += aspect * tall + Self.gap
        }
        if tiles.count < pieces.count { more = CGRect(x: x, y: 0, width: max(Self.moreWidth, width - x), height: Self.stripHeight) }
    }

    static func aspect(_ piece: FaceMakeVersion) -> CGFloat {
        let size = piece.shape
        return size.width / size.height
    }

    func frame(of reference: String) -> CGRect? { tiles.first { $0.id == reference }?.frame }

    func tiles(from top: CGFloat, to bottom: CGFloat) -> ArraySlice<Tile> {
        tiles[Self.visible(tiles.count, before: { tiles[$0].frame.maxY < top }, past: { tiles[$0].frame.minY > bottom })]
    }

    func days(from top: CGFloat, to bottom: CGFloat) -> ArraySlice<Day> {
        days[Self.visible(days.count, before: { days[$0].frame.maxY <= top }, past: { days[$0].frame.minY >= bottom })]
    }

    static func visible(_ count: Int, before: (Int) -> Bool, past: (Int) -> Bool) -> Range<Int> {
        func boundary(from start: Int, while inside: (Int) -> Bool) -> Int {
            var low = start, high = count
            while low < high {
                let mid = low + (high - low) / 2
                if inside(mid) { low = mid + 1 } else { high = mid }
            }
            return low
        }
        let first = boundary(from: 0, while: before)
        return first..<boundary(from: first, while: { !past($0) })
    }

    private static func words(for date: Date, now: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let before = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: before) { return "Yesterday" }
        let near = calendar.isDate(date, equalTo: now, toGranularity: .year)
        return near ? date.formatted(.dateTime.day().month(.abbreviated)) : date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}
