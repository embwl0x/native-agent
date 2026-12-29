import NativeAgentShared
import SwiftUI
// Blueprint: | `PageSheetStage.swift` | How a page opens a destination: `pageSheet(isPresented:)` and `pageSheet(item:)` present the system sheet, except under a `PageSheetStage` (`stagesSheets`, each HUD pane's own), where the destination takes the pane in place on the pane's own glass: its `ShellSheetHeader`'s title and Done become the stage's bar (`sheetBarInPlace`; a destination with no header gets the bar with Done alone), above it the rest of the pane given to the destination as the pane gives a page, its own size and never inside a scroll (`shellSheetFrame` filling it with no minimum, `PageSheetFrame`), so a list, scroll or editor in it is its one scroll at the pane's full height, and a destination with none scrolls itself there (`scrollsInPlace`), a destination it opens staged over it in turn, the swap crossfading; a presentation offers itself to the nearest stage host's own room (`PageSheetRoom`), its view refreshed each time its presenter draws and withdrawn as it ends, the newest offered on top, so a host learns of its destinations without reading the page beneath; the content beneath stays mounted, hidden, disabled, out of accessibility and out of chat's commands (its own `chatStage`, not shown), given back as it was; a page that was left (`FaceStage.left`) presents nothing, and one shown when its page is left closes with the leave, its binding cleared, while a pane only folded keeps its destination mounted, a system sheet stepping out of sight and back with it; each presentation is its own `SheetInPlace`, closed through its one `close` however it ends (its Done, `SheetDismiss`, Escape sent by the HUD to the pane's most recently drawn one, `top`, a pane closing, `closeAll`, its presenter going), which clears its own binding only while it is still the one shown and runs `onDismiss` once; a replacement ends it the way the system sheet does (a new item ends the old one with its `onDismiss`, a Boolean sheet whose content changes ends nothing); that room's size, read where a sheet draws and never by the page, caps the width and height of a system sheet at the size of the main window or stage that opened it, its minimum and ideal both yielding to that room; `sheetFaceStyle` keeps the pane's face style where a sheet draws the Mac's |

@MainActor
final class PageSheetStage {
    let bar: @MainActor (String?, @escaping @MainActor () -> Void) -> AnyView
    var changed: (@MainActor () -> Void)?
    private(set) var shown: [SheetInPlace] = [] { didSet { changed?() } }

    init(bar: @escaping @MainActor (String?, @escaping @MainActor () -> Void) -> AnyView) {
        self.bar = bar
    }

    var top: SheetInPlace? { shown.last }

    func closeAll() {
        for place in shown.reversed() { place.close() }
    }

    fileprivate func drawn(_ place: SheetInPlace) {
        guard !place.settled, !shown.contains(where: { $0 === place }) else { return }
        shown.append(place)
    }

    fileprivate func undrawn(_ place: SheetInPlace) {
        shown.removeAll { $0 === place }
    }
}

@MainActor
final class SheetInPlace {
    let id = UUID()
    let stage: PageSheetStage
    fileprivate var settled = false
    fileprivate weak var room: PageSheetRoom?
    private let closing: @MainActor (SheetInPlace) -> Void

    fileprivate init(stage: PageSheetStage, room: PageSheetRoom, closing: @escaping @MainActor (SheetInPlace) -> Void) {
        self.stage = stage
        self.room = room
        self.closing = closing
    }

    func close() { closing(self) }
}

struct PageSheetEntry {
    let place: SheetInPlace
    var view: AnyView
}

@MainActor @Observable
final class PageSheetRoom {
    private(set) var entries: [PageSheetEntry] = []
    fileprivate(set) var size: CGSize?

    fileprivate func offer(_ place: SheetInPlace, _ view: AnyView) {
        if let index = entries.firstIndex(where: { $0.place === place }) {
            entries[index].view = view
        } else if !place.settled {
            entries.append(PageSheetEntry(place: place, view: view))
        }
    }

    fileprivate func withdraw(_ place: SheetInPlace) {
        entries.removeAll { $0.place === place }
    }
}

extension EnvironmentValues {
    @Entry var pageSheetStage: PageSheetStage? = nil
    @Entry var pageSheetRoom: PageSheetRoom? = nil
    @Entry var sheetInPlace: SheetInPlace? = nil
}

private struct SheetBarWords: @unchecked Sendable {
    let title: String?
    let done: () -> Void
}

private struct SheetBar: PreferenceKey {
    static var defaultValue: SheetBarWords? { nil }
    static func reduce(value: inout SheetBarWords?, nextValue: () -> SheetBarWords?) { value = value ?? nextValue() }
}

@propertyWrapper
@MainActor
struct SheetDismiss: DynamicProperty {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sheetInPlace) private var place

    init() {}

    var wrappedValue: @MainActor () -> Void {
        let inPlace = self.place, sheet = self.dismiss
        return { if let inPlace { inPlace.close() } else { sheet() } }
    }
}

extension View {
    func pageSheet<Sheet: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                @ViewBuilder content: @escaping () -> Sheet) -> some View {
        modifier(PageSheetPresenter(isPresented: isPresented, onDismiss: onDismiss, sheet: content))
    }

    func pageSheet<Item: Identifiable, Sheet: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
                                                    @ViewBuilder content: @escaping (Item) -> Sheet) -> some View {
        modifier(PageSheetItemPresenter(item: item, onDismiss: onDismiss, sheet: content))
    }

    func stagesSheets(_ stage: PageSheetStage) -> some View {
        modifier(PageSheetStageHost(stage: stage))
    }

    func sheetFaceStyle() -> some View {
        modifier(SheetFaceStyle())
    }

    func scrollsInPlace() -> some View {
        modifier(ScrollsInPlace())
    }

    func sheetBarInPlace(_ title: String?, _ done: @escaping () -> Void) -> some View {
        modifier(SheetBarInPlace(words: SheetBarWords(title: title, done: done)))
    }
}

struct WindowSheetRoom: ViewModifier {
    @State private var room = PageSheetRoom()

    func body(content: Content) -> some View {
        content.environment(\.pageSheetRoom, room)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { room.size = $0 }
    }
}

struct PageSheetFrame: ViewModifier {
    let size: ShellSheetSize
    @Environment(\.sheetInPlace) private var place
    @Environment(\.pageSheetRoom) private var room

    func body(content: Content) -> some View {
        if place == nil {
            let most = room?.size ?? CGSize(width: CGFloat.infinity, height: .infinity)
            content.frame(minWidth: min(size.minimum.width, most.width), idealWidth: min(size.ideal.width, most.width),
                          maxWidth: room?.size?.width, minHeight: min(size.minimum.height, most.height),
                          idealHeight: min(size.ideal.height, most.height), maxHeight: room?.size?.height)
        } else {
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

private struct SheetBarInPlace: ViewModifier {
    let words: SheetBarWords
    @Environment(\.sheetInPlace) private var place

    func body(content: Content) -> some View {
        if place == nil { content } else { Color.clear.frame(width: 0, height: 0).preference(key: SheetBar.self, value: words) }
    }
}

@MainActor
private final class PageSheetShowing {
    private var identity: AnyHashable?
    private var current: SheetInPlace?
    private var registered: SheetInPlace?
    private var clear: @MainActor () -> Void = {}
    private var onDismiss: (() -> Void)?

    func present(_ next: AnyHashable?, on stage: PageSheetStage, in room: PageSheetRoom, clear: @escaping @MainActor () -> Void,
                 onDismiss: (() -> Void)?) -> SheetInPlace? {
        self.clear = clear
        self.onDismiss = onDismiss
        if next != identity {
            identity = next
            current = next == nil ? nil : SheetInPlace(stage: stage, room: room) { [weak self] place in self?.close(place) }
        }
        return current
    }

    func shift() {
        if let was = registered, was !== current { end(was) }
        registered = current
    }

    func removed() {
        if let current { close(current) }
        if let registered { end(registered) }
    }

    private func close(_ place: SheetInPlace) {
        if current === place { clear() }
        end(place)
    }

    private func end(_ place: SheetInPlace) {
        guard !place.settled else { return }
        place.settled = true
        place.room?.withdraw(place)
        place.stage.undrawn(place)
        onDismiss?()
    }
}

private struct PageSheetPresenter<Sheet: View>: ViewModifier {
    @Binding var isPresented: Bool
    let onDismiss: (() -> Void)?
    let sheet: () -> Sheet
    @Environment(\.pageSheetStage) private var stage
    @Environment(\.pageSheetRoom) private var room
    @Environment(\.facePageStage) private var pageStage
    @State private var showing = PageSheetShowing()

    func body(content: Content) -> some View {
        Group {
            if let stage, let room {
                let binding = $isPresented
                let place = showing.present(isPresented && !pageStage.left ? AnyHashable(true) : nil, on: stage, in: room,
                                            clear: { binding.wrappedValue = false }, onDismiss: onDismiss)
                content.modifier(PageSheetStaging(showing: showing, place: place, view: place == nil ? nil : AnyView(sheet())))
            } else {
                content.sheet(isPresented: Binding(get: { isPresented && pageStage.shown }, set: { if !pageStage.folded { isPresented = $0 } }),
                              onDismiss: onDismiss, content: sheet)
            }
        }
        .onChange(of: pageStage.left) { _, left in if left, isPresented { isPresented = false } }
    }
}

private struct PageSheetItemPresenter<Item: Identifiable, Sheet: View>: ViewModifier {
    @Binding var item: Item?
    let onDismiss: (() -> Void)?
    let sheet: (Item) -> Sheet
    @Environment(\.pageSheetStage) private var stage
    @Environment(\.pageSheetRoom) private var room
    @Environment(\.facePageStage) private var pageStage
    @State private var showing = PageSheetShowing()

    func body(content: Content) -> some View {
        Group {
            if let stage, let room {
                let binding = $item
                let place = showing.present(pageStage.left ? nil : item.map { AnyHashable($0.id) }, on: stage, in: room,
                                            clear: { binding.wrappedValue = nil }, onDismiss: onDismiss)
                content.modifier(PageSheetStaging(showing: showing, place: place, view: place == nil ? nil : item.map { AnyView(sheet($0)) }))
            } else {
                content.sheet(item: Binding(get: { pageStage.shown ? item : nil }, set: { if !pageStage.folded { item = $0 } }), onDismiss: onDismiss, content: sheet)
            }
        }
        .onChange(of: pageStage.left) { _, left in if left, item != nil { item = nil } }
    }
}

private struct PageSheetStaging: ViewModifier {
    let showing: PageSheetShowing
    let place: SheetInPlace?
    let view: AnyView?

    func body(content: Content) -> some View {
        if let place, let view { place.room?.offer(place, view) }
        return content
            .onChange(of: place?.id, initial: true) { showing.shift() }
            .onDisappear { showing.removed() }
    }
}

private struct PageSheetStageHost: ViewModifier {
    @Environment(\.faceDrawing) private var drawing
    @State private var beneath = FaceStage(shown: false)
    let stage: PageSheetStage
    @Environment(\.chatStage) private var chatStage
    @State private var room = PageSheetRoom()

    func body(content: Content) -> some View {
        let top = room.entries.last
        let covered = top != nil
        return content
            .environment(\.pageSheetRoom, room)
            .environment(\.faceDrawing, beneath)
            .onChange(of: drawing.shown && !covered, initial: true) { _, now in beneath.shown = now }
            .disabled(covered)
            .opacity(covered ? 0 : 1)
            .allowsHitTesting(!covered)
            .accessibilityHidden(covered)
            .faceStage(\.chatStage, shown: !covered && chatStage.shown)
            .animation(NativeAgentMotion.crossfade, value: covered)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { room.size = $0 }
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    if let top {
                        PageSheetLayer(entry: top, stage: stage)
                            .id(top.place.id)
                            .transition(NativeAgentMotion.reveal(anchor: .center))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .animation(NativeAgentMotion.crossfade, value: top?.place.id)
            }
            .environment(\.pageSheetStage, stage)
    }
}

private struct PageSheetLayer: View {
    let entry: PageSheetEntry
    let stage: PageSheetStage
    @State private var barHeight: CGFloat = 0

    var body: some View {
        let place = entry.place
        entry.view.environment(\.sheetInPlace, place)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, barHeight)
        .overlayPreferenceValue(SheetBar.self, alignment: .top) { words in
            stage.bar(words?.title, { if let words { words.done() } else { place.close() } })
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
        }
        .transformPreference(SheetBar.self) { $0 = nil }
        .stagesSheets(stage)
        .onAppear { stage.drawn(place) }
        .onDisappear { stage.undrawn(place) }
    }
}

private struct SheetFaceStyle: ViewModifier {
    @Environment(\.sheetInPlace) private var place

    func body(content: Content) -> some View {
        if place == nil { content.macFaceStyle() } else { content }
    }
}

private struct ScrollsInPlace: ViewModifier {
    @Environment(\.sheetInPlace) private var place

    func body(content: Content) -> some View {
        if place == nil { content } else { ScrollView(.vertical) { content } }
    }
}
