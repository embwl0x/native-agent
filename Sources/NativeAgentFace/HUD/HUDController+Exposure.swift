import AppKit
import NativeAgentShared
// Blueprint: | `HUDController+Exposure.swift` | Screen, sleep and overlap evidence for transcript reading and for watch lines on the card and in the opened view. A line counts only while uncovered and the user is at the Mac. |

enum HUDReadable: Hashable {
    case line(String), visit
}

struct HUDSight {
    let said: HUDWatched
    let began: TimeInterval
    var seen: TimeInterval = 0
    var since: TimeInterval?
}

extension HUDController {
    private static let settling: TimeInterval = 4
    private static let charactersPerSecond: Double = 17
    private static let justHere: TimeInterval = 30

    var cardScreen: NSScreen? { panels[.presence].flatMap { Self.screen(containing: resting($0)) } }

    func coverObservers() -> [NSObjectProtocol] {
        let center = NSWorkspace.shared.notificationCenter
        let judge: @Sendable (Notification) -> Void = { notice in
            let sleeps = notice.name == NSWorkspace.screensDidSleepNotification, turns = notice.name == NSWorkspace.activeSpaceDidChangeNotification
            MainActor.assumeIsolated {
                if !turns { HUDController.shared.asleep = sleeps }
                HUDController.shared.judgeCover()
            }
        }
        return [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification]
            .map { center.addObserver(forName: $0, object: nil, queue: .main, using: judge) }
    }

    func judgeCover() {
        guard isOn else { return }
        judgeSeen()
        HUDTouch.shared.reordered()
        HUDTouch.shared.follow()
    }

    func rest(_ thing: HUDReadable) {
        readings.removeValue(forKey: thing)?.invalidate()
        if let since = sights[thing]?.since { sights[thing]?.seen += ProcessInfo.processInfo.systemUptime - since }
        sights[thing]?.since = nil
    }

    func reads(_ thing: HUDReadable, _ said: HUDWatched) -> Bool {
        if readings[thing] != nil, sights[thing]?.said == said { return false }
        rest(thing)
        let now = ProcessInfo.processInfo.systemUptime
        let sight = sights[thing].flatMap { $0.said == said ? $0 : nil } ?? HUDSight(said: said, began: now)
        sights[thing] = sight
        let length = said.title.count + said.line.words.count
        let left = Self.settling + Double(length) / Self.charactersPerSecond - sight.seen
        guard left > 0 else {
            if Self.idle < now - sight.began + Self.justHere { return true }
            sights[thing] = nil
            userAway = true
            return false
        }
        sights[thing]?.since = now
        guard thing != .visit else { return false }
        let timer = Timer(timeInterval: left, repeats: false) { _ in
            MainActor.assumeIsolated {
                HUDController.shared.rest(thing)
                HUDController.shared.judgeLines()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        readings[thing] = timer
        return false
    }

    func endReadings() {
        for thing in Array(readings.keys) { rest(thing) }
        sights = [:]
        userAway = false
    }

    private static var idle: TimeInterval {
        CGEventType(rawValue: ~0).map { max(0, CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0)) } ?? 0
    }

    func judgePointer() {
        if userAway, Self.idle < 1 {
            userAway = false
            return judgeSeen()
        }
    }

    func judgeCovered() {
        if let panel = visitPanel, covered(panel) != visitCovered { judgeVisit() }
        if !watches.isEmpty, let card = panels[.presence], covered(card) != cardCovered { judgeLines() }
        guard chat != .away, let panel = panels[.chat], covered(panel) != chatCovered else { return }
        judgeReading()
    }

    func covered(_ panel: HUDPanel) -> Bool {
        let glass = HUDTouch.solid(panel)
        return panels.values.contains {
            $0 !== panel && $0.isVisible && $0.opening == nil && rank($0) > rank(panel) && HUDTouch.solid($0).intersects(glass)
        }
    }

    func shows(_ panel: HUDPanel) -> Bool {
        !asleep && panel.presence == 1 && panel.occlusionState.contains(.visible) && !panel.inHand && HUDMotion.destination(panel) == nil
    }

    func judgeSeen() {
        judgeReading()
        judgeLines()
    }

    var chatInSight: Bool {
        guard chat != .away, let panel = panels[.chat], chatTranscript.controller?.textView.window === panel else { return false }
        return shows(panel) && !covered(panel) && !staging(.chat) && panel.attachedSheet == nil
    }

    func judgeReading() {
        chatTranscript.controller?.noteSight()
        chatCovered = panels[.chat].map(covered) == true
    }
}
