import AppKit
import NativeAgentShared
import SwiftUI
import WebKit
// Blueprint: | `FaceSourcePages.swift` | `FaceSourcePages`: the window's one owner of what runs in a view (`FaceSourceThing`: its live page, movie or Make mockup), held by its place in the pane and its source for as long as the pane's face draws that source: a host (`FaceSourceStand`) says whether it is in sight, the newest one in sight has the thing itself (chat, desktop, Work: handed over, never a second), and with none it is taken out of the window and paused, whole, until one is; at most `restedLimit` rest, the longest out of sight ended first and one the user typed in or is playing last; ended when the face draws that source no more or the pane goes, though a host still on its way out keeps the picture it has; and what each says for the agent's pane.read: the failure of any, and of each live page what it shows now (from one snapshot of its address, title and the text in its viewport) or that it is not seen |

@MainActor protocol FaceSourceThing: AnyObject {
    var view: NSView { get }
    var failure: String? { get }
    var inUse: Bool { get }
    func show(_ shown: Bool)
    func end()
}

struct FaceSourceSpot {
    let seen: PartFace.Seen
    let page: String
    let key: String
    let here: Bool
    let shown: Bool
    var place: String { page + "#" + key }
}

@MainActor enum FaceSourcePages {
    static let restedLimit = 5
    private static var held: [String: Held] = [:]
    private static var following: [String: Task<Void, Never>] = [:]
    private static var faults: [String: PaneViewSight] = [:]
    private static var rests = 0
    private static weak var feed: FaceFeed?
    private static let snapshot = """
        const root = document.body || document.documentElement;
        const walk = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
        const seen = [];
        let size = 0, node;
        while ((node = walk.nextNode()) && size < 24576) {
            const text = node.nodeValue.trim();
            if (!text) continue;
            const range = document.createRange();
            range.selectNodeContents(node);
            const box = range.getBoundingClientRect();
            if (box.width > 0 && box.bottom > 0 && box.right > 0 && box.top < innerHeight && box.left < innerWidth) {
                seen.push(text);
                size += text.length;
            }
        }
        return {url: location.href, title: document.title, text: seen.join("\\n")};
        """

    final class Held {
        let place: String
        let source: String
        let thing: any FaceSourceThing
        fileprivate var stands: [Weak] = []
        fileprivate var rested = 0
        fileprivate var over = false

        init(_ spot: FaceSourceSpot, _ thing: any FaceSourceThing) {
            (place, source, self.thing) = (spot.place, spot.seen.key, thing)
        }
    }

    fileprivate struct Weak { weak var stand: FaceSourceStand.Stand? }

    static func open(_ feed: FaceFeed) { self.feed = feed }

    static func thing<Thing: FaceSourceThing>(_ spot: FaceSourceSpot, _ make: () -> Thing) -> Thing {
        let id = spot.place + "|" + spot.seen.key + "|" + String(describing: Thing.self)
        if let entry = held[id], let thing = entry.thing as? Thing {
            if thing.failure == nil || !entry.stands.isEmpty { return thing }
            drop(id)
        }
        let made = make()
        held[id] = Held(spot, made)
        follow(spot.page)
        return made
    }

    static func entry(_ thing: any FaceSourceThing) -> Held? { held.values.first { $0.thing === thing } }

    static func arrive(_ stand: FaceSourceStand.Stand, at entry: Held) {
        entry.stands.append(Weak(stand: stand))
        settle(entry)
    }

    static func leave(_ stand: FaceSourceStand.Stand, from entry: Held) {
        entry.stands.removeAll { $0.stand === stand }
        settle(entry)
    }

    static func settle(_ entry: Held) {
        entry.stands.removeAll { $0.stand == nil }
        if let stand = entry.stands.last?.stand {
            if entry.thing.view.superview !== stand {
                stand.addSubview(entry.thing.view)
                stand.fit()
            }
            return entry.thing.show(stand.shown)
        }
        entry.thing.show(false)
        entry.thing.view.removeFromSuperview()
        if entry.over { return entry.thing.end() }
        rests += 1
        entry.rested = rests
        let resting = held.filter { $0.value.stands.isEmpty && $0.value.rested > 0 }
        guard resting.count > restedLimit else { return }
        if let first = resting.min(by: { ($0.value.thing.inUse ? 1 : 0, $0.value.rested) < ($1.value.thing.inUse ? 1 : 0, $1.value.rested) }) {
            drop(first.key)
        }
    }

    static func end(_ page: String) {
        following.removeValue(forKey: page)?.cancel()
        for (id, entry) in held where entry.place.hasPrefix(page + "#") { drop(id) }
    }

    static func stopped(_ thing: any FaceSourceThing) -> Bool {
        guard let (id, _) = held.first(where: { $0.value.thing === thing && $0.value.stands.isEmpty }) else { return false }
        drop(id)
        return true
    }

    private static func drop(_ id: String) {
        guard let entry = held.removeValue(forKey: id) else { return }
        entry.over = true
        if entry.stands.isEmpty { entry.thing.end() }
    }

    private static func follow(_ page: String) {
        guard following[page] == nil, let feed else { return }
        let faces = Observations { feed.slot(.page(page)).value(as: PartFaceSnapshot.self) }
        following[page] = Task { for await _ in faces { keep(page) } }
    }

    private static func keep(_ page: String) {
        guard let face = feed?.slot(.page(page)).value(as: PartFaceSnapshot.self)?.drawnFace else { return }
        let drawn = Set(face.sections.compactMap(\.block).compactMap { block in
            block.view?.seen.flatMap { $0.refused == nil ? page + "#" + block.key + "|" + $0.key : nil }
        })
        for (id, entry) in held where entry.place.hasPrefix(page + "#") && !drawn.contains(entry.place + "|" + entry.source) { drop(id) }
    }

    static func note(_ seen: PartFace.Seen, _ failure: String?) {
        guard let place = seen.place else { return }
        faults[place] = failure.map { PaneViewSight(key: "", source: seen.url, url: nil, title: nil, text: nil, failure: $0) }
    }

    static func read(_ pane: String) async -> [PaneViewSight] {
        var sights: [PaneViewSight] = []
        for entry in held.values.sorted(by: { $0.place < $1.place }) where entry.place.hasPrefix(pane + "#") {
            let page = entry.thing as? FaceSourcePage
            if page?.served != nil { continue }
            let key = String(entry.place.dropFirst(pane.count + 1))
            let source = page?.source.absoluteString ?? (entry.thing as? FaceSourcePlay)?.source
            func failed(_ words: String) -> PaneViewSight {
                PaneViewSight(key: key, source: source, url: nil, title: nil, text: nil, failure: words)
            }
            if let failure = entry.thing.failure { sights.append(failed(failure)); continue }
            guard let page else { continue }
            guard page.shown else {
                sights.append(failed("it is not seen now (its pane is covered, scrolled past it or away), so it is not read"))
                continue
            }
            let answer = try? await page.web.callAsyncJavaScript(snapshot, arguments: [:], in: nil, contentWorld: .defaultClient)
            guard let read = answer as? [String: Any], let text = read["text"] as? String else {
                sights.append(failed("its page could not be read just now"))
                continue
            }
            sights.append(PaneViewSight(key: key, source: source, url: read["url"] as? String, title: read["title"] as? String,
                                        text: String(text.prefix(PaneViewSight.textLimit)), failure: nil))
        }
        for (place, fault) in faults.sorted(by: { $0.key < $1.key }) where place.hasPrefix(pane + "#") {
            var sight = fault
            sight.key = String(place.dropFirst(pane.count + 1))
            if !sights.contains(where: { $0.key == sight.key }) { sights.append(sight) }
        }
        return sights
    }
}

struct FaceSourceHeld<Thing: FaceSourceThing, Content: View>: View {
    let spot: FaceSourceSpot
    let make: () -> Thing
    @ViewBuilder let content: (Thing) -> Content
    @State private var thing: Thing?

    var body: some View {
        ZStack {
            if let thing { content(thing) } else { Rectangle().fill(.foreground.opacity(0.06)) }
        }
        .onChange(of: spot.here, initial: true) { if spot.here { thing = FaceSourcePages.thing(spot, make) } }
    }
}

struct FaceSourceStand: NSViewRepresentable {
    let thing: any FaceSourceThing
    let spot: FaceSourceSpot

    final class Stand: NSView {
        fileprivate(set) var shown = false
        private var entry: FaceSourcePages.Held?

        func say(_ here: Bool, _ shown: Bool, of thing: any FaceSourceThing) {
            self.shown = shown
            if let entry, !here || entry.thing !== thing { leave(entry) }
            if let entry { FaceSourcePages.settle(entry) }
            else if here, let found = FaceSourcePages.entry(thing) {
                entry = found
                FaceSourcePages.arrive(self, at: found)
            }
        }

        func leave() { if let entry { leave(entry) } }

        private func leave(_ held: FaceSourcePages.Held) {
            entry = nil
            FaceSourcePages.leave(self, from: held)
        }

        func fit() {
            guard !bounds.isEmpty else { return }
            for view in subviews where view.frame != bounds { view.frame = bounds }
        }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            fit()
        }
    }

    func makeNSView(context: Context) -> Stand { Stand() }
    func updateNSView(_ stand: Stand, context: Context) { stand.say(spot.here, spot.shown, of: thing) }
    static func dismantleNSView(_ stand: Stand, coordinator: ()) { stand.leave() }
}

@MainActor final class FaceSourceTyping: NSObject, WKScriptMessageHandler {
    private(set) var typed = false
    private static let hears = "addEventListener('input', event => { if (event.isTrusted) webkit.messageHandlers.typed.postMessage(0) }, true)"

    func listen(in controller: WKUserContentController) {
        controller.add(self, contentWorld: .defaultClient, name: "typed")
        controller.addUserScript(WKUserScript(source: Self.hears, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { typed = true }
    func forget() { typed = false }
}
