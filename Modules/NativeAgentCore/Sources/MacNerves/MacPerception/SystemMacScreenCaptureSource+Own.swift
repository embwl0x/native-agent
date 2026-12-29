import CoreGraphics
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `SystemMacScreenCaptureSource+Own.swift` | `captureOwn`: NativeAgent's own windows as the user sees them, one picture of each place on each display where they stand with what is over and behind them, taken again if what may be shown changed meanwhile, and the names of those that are covered, put away, or left out because a key or sign-in may be open in them |

public struct MacOwnSight: Sendable {
    public struct Place: Sendable {
        public let windows: [String]
        public let shot: MacScreenShot
    }

    public var places: [Place] = []
    public var covered: [String] = []
    public var entry: [String] = []
    public var away: [String] = []
}

extension SystemMacScreenCaptureSource {
    private typealias Standing = (names: [String], frame: CGRect)

    private static let surround = 24.0

    @concurrent public func captureOwn(titled asked: String?, context: MacOperationContext) async throws -> MacOwnSight {
        let raw = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        let titles = Dictionary(raw.compactMap { value in
            (value[kCGWindowNumber as String] as? Int).map { ($0, value[kCGWindowName as String] as? String ?? "") }
        }) { first, _ in first }
        var sight = MacOwnSight()
        var standing: [Standing] = []
        let shown = PersonOnlyWindows.sight
        for window in SystemMacVisualObstructionProbe.windows(everywhere: true, own: true)
        where PersonOnlyWindows.isOwnProcess(window.ownerPID) && window.alpha > 0.05 {
            let name = PersonOnlyWindows.name(number: window.number)?.trimmedNonEmpty ?? titles[window.number]?.trimmedNonEmpty
            if let asked, name?.localizedCaseInsensitiveContains(asked) != true { continue }
            if !window.onScreen {
                if let name, window.layer == 0, window.frame.w >= 100, window.frame.h >= 60 { sight.away.append(name) }
            } else if !shown.shows(window.number, of: window.ownerPID) {
                sight.entry.append(name ?? "a window without a name")
            } else if MacSeat.inView(window.number) == false {
                if let name { sight.covered.append(name) }
            } else {
                standing.append(([name].compactMap { $0 }, window.frame.rect))
            }
        }
        for place in Self.displays().flatMap({ Self.places(standing, on: $0) }) {
            var revision: Int
            var shot: MacScreenShot
            repeat {
                try Task.checkCancellation()
                revision = PersonOnlyWindows.sight.revision
                shot = try await capture(rect: MacAXFrame(place.frame), of: nil, showingOwn: true, context: context).get()
            } while PersonOnlyWindows.sight.revision != revision
            sight.places.append(.init(windows: place.names, shot: shot))
        }
        return sight
    }

    private static func displays() -> [CGRect] {
        var count: UInt32 = 0
        guard unsafe CGGetActiveDisplayList(0, nil, &count) == .success else { return [] }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard unsafe CGGetActiveDisplayList(count, &displays, &count) == .success else { return [] }
        return displays.prefix(Int(count)).filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }.map(CGDisplayBounds)
    }

    private static func places(_ windows: [Standing], on display: CGRect) -> [Standing] {
        var places: [Standing] = []
        for window in windows {
            let part = window.frame.intersection(display)
            guard !part.isNull, part.width >= 1, part.height >= 1 else { continue }
            var place: Standing = (window.names, part.insetBy(dx: -surround, dy: -surround).intersection(display))
            while let near = places.firstIndex(where: { $0.frame.intersects(place.frame) }) {
                let met = places.remove(at: near)
                place = (met.names + place.names, met.frame.union(place.frame))
            }
            places.append(place)
        }
        return places
    }
}
