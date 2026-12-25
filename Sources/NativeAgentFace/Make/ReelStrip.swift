import NativeAgentShared
import SwiftUI
// Blueprint: | `ReelStrip.swift` | `ReelStrip`: a film's places in one row, each as wide as it is long, with its picture from the film and its words under it, and its sounds as waves below them where they lie: pressed, a place plays from there; dragged, it takes another's turn; its trailing edge dragged gives its length; its words pressed are written in place; a sound is dragged to where it starts and by its edge to its length; a line stands where the film is and the row follows it; what a take is missing stands under its place |

struct ReelStrip: View {
    private struct Hand: Equatable {
        enum Part { case turn, start, length }
        let id: String
        let part: Part
        let scale: CGFloat
        var by: CGFloat = 0
    }

    private static let space = "reel-strip"
    private static let tall: CGFloat = 72
    private static let soundTall: CGFloat = 30
    private static let edge: CGFloat = 8
    private static let writingWidth: CGFloat = 220
    private static let closest: CGFloat = 18

    let reel: Reel
    let play: ReelPlay
    let edits: MakeEdits<Reel>
    let changeable: Bool
    let titles: [String: String]
    @Binding var chosen: String?
    @Environment(AppModel.self) private var appModel
    @State private var room: CGFloat = 0
    @State private var hand: Hand?
    @State private var writing: String?

    var body: some View {
        let shown = held, places = shown.places, seconds = places.last?.end ?? 0
        let scale = hand?.scale ?? self.scale(for: seconds)
        let lanes = self.lanes(in: shown, seconds: seconds)
        ScrollViewReader { row in
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(places) { place in
                            box(place, width: place.seconds * scale, last: place.id == places.last?.id)
                                .offset(x: carried(place, scale: scale))
                                .zIndex(hand?.id == place.id || writing == place.id ? 1 : 0)
                                .id(place.id)
                        }
                    }
                    .animation(NativeAgentMotion.glide, value: places.map(\.id))
                    ForEach(lanes.indices, id: \.self) { lane(lanes[$0], seconds: seconds, scale: scale) }
                }
                .frame(minWidth: seconds * scale, alignment: .topLeading)
                .overlay(alignment: .topLeading) { ReelHead(play: play, scale: scale) }
                .coordinateSpace(.named(Self.space))
            }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
            .onChange(of: play.place) { _, now in
                guard let now, hand == nil, writing == nil, play.isPlaying else { return }
                withAnimation(NativeAgentMotion.glide) { row.scrollTo(now) }
            }
        }
    }

    private func scale(for seconds: Double) -> CGFloat {
        seconds > 0 ? max(room / seconds, Self.closest) : Self.closest
    }

    private var held: Reel {
        guard let hand else { return reel }
        var held = reel
        _ = lay(hand, on: &held)
        return held
    }

    private func lay(_ hand: Hand, on reel: inout Reel) -> Bool {
        switch hand.part {
        case .turn: reel.move(hand.id, toPlace: turn(of: hand))
        case .start: reel.set(hand.id, "at", max(0, stepped((self.reel.sounds.first { $0.id == hand.id }?.at ?? 0) + hand.by / hand.scale)))
        case .length: reel.set(hand.id, "seconds", min(Reel.longestPart, max(0.1, stepped(length(of: hand.id) + hand.by / hand.scale))))
        }
    }

    private func turn(of hand: Hand) -> Int {
        let places = reel.places
        guard let mine = places.first(where: { $0.id == hand.id }) else { return 0 }
        let middle: Double = (mine.at + mine.seconds / 2) + hand.by / hand.scale
        return places.count { $0.id != hand.id && $0.at + $0.seconds / 2 < middle }
    }

    private func carried(_ place: Reel.Place, scale: CGFloat) -> CGFloat {
        guard let hand, hand.part == .turn, hand.id == place.id, let from = reel.places.first(where: { $0.id == place.id }) else { return 0 }
        return hand.by + (from.at - place.at) * scale
    }

    private func stepped(_ seconds: Double) -> Double { (seconds * 10).rounded() / 10 }

    private func length(of id: String) -> Double {
        if let place = reel.places.first(where: { $0.id == id }) { return place.seconds }
        return reel.sounds.first { $0.id == id }.map { length(of: $0, seconds: reel.seconds) } ?? 0
    }

    private func length(of sound: Reel.Sound, seconds: Double) -> Double {
        sound.seconds ?? play.film?.lengths[sound.id] ?? max(0.1, seconds - sound.at)
    }

    private func grip(_ id: String, _ part: Hand.Part) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .onChanged { value in
                guard changeable else { return }
                var now = hand ?? Hand(id: id, part: part, scale: scale(for: reel.seconds))
                guard now.id == id, now.part == part else { return }
                now.by = value.translation.width
                hand = now
            }
            .onEnded { _ in
                guard let now = hand, now.id == id, now.part == part else { return }
                var after = reel
                let changed = lay(now, on: &after)
                NativeAgentMotion.show(.moved) {
                    if changed { finish(now, after: after) }
                    hand = nil
                }
            }
    }

    private func finish(_ hand: Hand, after: Reel) {
        guard let element = after.document.element(hand.id) else { return }
        switch hand.part {
        case .turn:
            let place = turn(of: hand)
            change("The new turn of " + called(hand.id), hand.id) { $0.move(hand.id, toPlace: place) }
        case .start:
            let at = element.number("at") ?? 0
            change("The new start of " + called(hand.id), hand.id) { $0.set(hand.id, "at", at) }
        case .length:
            let seconds = element.number("seconds") ?? Reel.usualSeconds
            change("The new length of " + called(hand.id), hand.id) { $0.set(hand.id, "seconds", seconds) }
        }
    }

    private func change(_ what: String, _ id: String?, _ apply: @escaping (inout Reel) -> Bool) {
        edits.change(.init(words: what, stands: { reel in id.map { reel.document.element($0) != nil } ?? true }, apply: apply), seen: edits.newer, appModel: appModel)
    }

    private func called(_ id: String) -> String {
        let words = PartFace.oneLine(reel.document.element(id)?.string("text") ?? "", limit: 60)
        return words.isEmpty ? id : "\u{201C}" + words + "\u{201D}"
    }

    private func longer(_ id: String, by seconds: Double) {
        let now = min(Reel.longestPart, max(0.1, stepped(length(of: id) + seconds)))
        NativeAgentMotion.show(.changed) { change("The new length of " + called(id), id) { $0.set(id, "seconds", now) } }
    }

    private func turned(_ place: Reel.Place, by step: Int) {
        guard let at = reel.places.firstIndex(where: { $0.id == place.id }), reel.places.indices.contains(at + step) else { return }
        NativeAgentMotion.show(.moved) { change("The new turn of " + called(place.id), place.id) { $0.move(place.id, toPlace: at + step) } }
    }

    private func remove(_ id: String) {
        NativeAgentMotion.show(.left) { change("Taking out " + called(id), nil) { $0.document.remove(id) } }
    }

    private func start(_ place: Reel.Place) {
        chosen = place.id
        play.play(from: place.at)
    }

    private func box(_ place: Reel.Place, width: CGFloat, last: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous), note = play.film?.notes[place.id]
        let said = place.words.isEmpty ? place.take.flatMap { titles[$0.ref] } ?? "Place" : place.words
        return VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            ZStack {
                shape.fill(NativeAgentShell.quietFill)
                if let picture = play.pictures[place.id] {
                    Image(decorative: picture, scale: 1).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: max(1, width - 2), height: Self.tall)
                        .transition(NativeAgentMotion.fade)
                }
            }
            .frame(width: max(1, width - 2), height: Self.tall)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(chosen == place.id ? NativeAgentShell.text : NativeAgentShell.hairline, lineWidth: chosen == place.id ? 1.5 : 0.5)
            }
            .contentShape(Rectangle())
            .onTapGesture { start(place) }
            .gesture(grip(place.id, .turn))
            .overlay(alignment: .trailing) { if changeable { edge(place.id, wide: width) } }
            .help(Reel.clock(place.at) + ", " + long(place.seconds))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(said)
            .accessibilityValue([Reel.clock(place.at), long(place.seconds), note].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { start(place) }
            .accessibilityActions {
                if changeable {
                    Button("Longer") { longer(place.id, by: 0.5) }
                    Button("Shorter") { longer(place.id, by: -0.5) }
                    Button("Earlier in the film") { turned(place, by: -1) }
                    Button("Later in the film") { turned(place, by: 1) }
                    Button("Change its words") { writing = place.id }
                    Button("Take it out") { remove(place.id) }
                }
            }
            words(place, width: width, last: last)
            if let note {
                Text(note).font(ShellType.caption).foregroundStyle(ShellInk.trouble).lineLimit(2)
                    .frame(width: max(1, width - NativeAgentSpacing.xs), alignment: .leading)
            }
        }
        .frame(width: width, alignment: .topLeading)
        .contextMenu {
            Button("Play from here") { start(place) }
            if let take = place.take { Button("Show its take") { MadeHand.show(take.ref, version: take.version.map(String.init), appModel) } }
            if changeable {
                Button("Change its words") { writing = place.id }
                Divider()
                Button("Take it out") { remove(place.id) }
            }
        }
    }

    @ViewBuilder private func words(_ place: Reel.Place, width: CGFloat, last: Bool) -> some View {
        if writing == place.id {
            BoardWordsEditor(text: place.words, font: ShellType.label, opens: { edits.finishOpen = $0 }) { words, opening in
                writing = nil
                if let words { edits.write(BoardSpot(id: place.id, opening: opening), words, seen: edits.newer, appModel: appModel) }
            }
            .foregroundStyle(ShellInk.text)
            .padding(NativeAgentSpacing.xs)
            .frame(width: max(width, Self.writingWidth), alignment: .topLeading)
            .background(TodayPalette.sheetFill, in: RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous))
            .frame(width: width, alignment: last ? .topTrailing : .topLeading)
        } else {
            Text(place.words.isEmpty ? "No words" : place.words)
                .font(ShellType.label).foregroundStyle(place.words.isEmpty ? ShellInk.faint : .text).lineLimit(2)
                .frame(width: max(1, width - NativeAgentSpacing.xs), alignment: .topLeading)
                .contentShape(Rectangle())
                .onTapGesture { if changeable { writing = place.id } }
                .help(place.words)
                .accessibilityAddTraits(changeable ? .isButton : [])
                .accessibilityHint(changeable ? "Changes its words" : "")
        }
    }

    private func edge(_ id: String, wide: CGFloat) -> some View {
        Color.clear.frame(width: min(Self.edge, wide / 3)).contentShape(Rectangle())
            .pointerStyle(.frameResize(position: .trailing))
            .gesture(grip(id, .length))
            .accessibilityHidden(true)
    }

    private func long(_ seconds: Double) -> String { Reel.length(seconds) + (seconds == 1 ? " second" : " seconds") }

    private func lanes(in reel: Reel, seconds: Double) -> [[Reel.Sound]] {
        var lanes: [[Reel.Sound]] = [], ends: [Double] = []
        for sound in reel.sounds.sorted(by: { $0.at < $1.at }) {
            let end = sound.at + length(of: sound, seconds: seconds)
            if let free = ends.firstIndex(where: { $0 <= sound.at }) {
                lanes[free].append(sound)
                ends[free] = end
            } else {
                lanes.append([sound])
                ends.append(end)
            }
        }
        return lanes
    }

    private func lane(_ sounds: [Reel.Sound], seconds: Double, scale: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(sounds) { sound in
                let duration = length(of: sound, seconds: seconds)
                bar(sound, width: max(2, duration * scale), seconds: duration, scale: scale)
                    .offset(x: sound.at * scale)
            }
        }
    }

    private func bar(_ sound: Reel.Sound, width: CGFloat, seconds: Double, scale: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous), note = play.film?.notes[sound.id]
        let name = sound.words.isEmpty ? sound.take.flatMap { titles[$0.ref] } ?? "Sound" : sound.words
        return ZStack(alignment: .leading) {
            shape.fill(NativeAgentShell.quietFill)
            if let wave = play.wave(of: sound) {
                Rectangle().fill(ShellInk.quiet).mask(alignment: .leading) {
                    Image(decorative: wave.image, scale: 1).resizable()
                        .frame(width: max(1, wave.seconds * scale), height: Self.soundTall)
                        .offset(x: -sound.begins * scale)
                        .luminanceToAlpha()
                }
            }
            Text(note.map { name + ": " + $0 } ?? name).font(ShellType.caption).foregroundStyle(note == nil ? ShellInk.text : .trouble).lineLimit(1)
                .padding(.horizontal, NativeAgentSpacing.xs)
        }
        .frame(width: width, height: Self.soundTall)
        .clipShape(shape)
        .contentShape(Rectangle())
        .onTapGesture { play.play(from: sound.at) }
        .gesture(grip(sound.id, .start))
        .overlay(alignment: .trailing) { if changeable { edge(sound.id, wide: width) } }
        .help(name + ", from " + Reel.clock(sound.at) + ", " + long(seconds))
        .contextMenu {
            Button("Play from here") { play.play(from: sound.at) }
            if let take = sound.take { Button("Show its take") { MadeHand.show(take.ref, version: take.version.map(String.init), appModel) } }
            if changeable {
                Divider()
                Button("Take it out") { remove(sound.id) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(["Sound from " + Reel.clock(sound.at), long(seconds), note].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { play.play(from: sound.at) }
        .accessibilityActions {
            if changeable {
                Button("Longer") { longer(sound.id, by: 0.5) }
                Button("Shorter") { longer(sound.id, by: -0.5) }
                Button("Take it out") { remove(sound.id) }
            }
        }
    }
}

private struct ReelHead: View {
    let play: ReelPlay
    let scale: CGFloat

    var body: some View {
        Rectangle().fill(NativeAgentShell.text).frame(width: 1.5).offset(x: play.now * scale)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
