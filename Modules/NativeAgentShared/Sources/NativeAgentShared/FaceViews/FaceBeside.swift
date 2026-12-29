import CoreGraphics
import SwiftUI
// Blueprint: | `FaceBeside.swift` | `FaceBeside`: a list and the thing opened from it, the one shape every page opens an item in: beside the list where the page is wide enough for both, over it where it is not, told by the width on the first frame; the list is the same view in the same place either way, so it stands where it was when the item closes; the item has its own scroll and a Close that stays, Escape closes it from either side, and it takes the keyboard only when the user opened it (`takesFocus`); it comes and goes on a snappy spring (a cross-fade under Reduce Motion) |

public struct FaceBeside<Listing: View, Reading: View>: View {
    private let open: String?
    private let takesFocus: () -> Bool
    private let close: () -> Void
    private let listing: Listing
    private let reading: Reading
    @FocusState private var reads: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(open: String?, takesFocus: @escaping () -> Bool, close: @escaping () -> Void,
                @ViewBuilder listing: () -> Listing, @ViewBuilder reading: () -> Reading) {
        self.open = open; self.takesFocus = takesFocus; self.close = close; self.listing = listing(); self.reading = reading()
    }

    public var body: some View {
        GeometryReader { room in
            let wide = room.size.width >= 900
            let covered = open != nil && !wide
            let list = open != nil && wide ? (room.size.width * 0.45).rounded() : room.size.width
            ZStack(alignment: .topLeading) {
                listing
                    .frame(width: list, height: room.size.height, alignment: .topLeading)
                    .opacity(covered ? 0 : 1)
                    .disabled(covered)
                    .accessibilityHidden(covered)
                if open != nil {
                    HStack(spacing: 0) {
                        if wide { Divider() }
                        panel
                    }
                    .frame(width: wide ? room.size.width - list : room.size.width, height: room.size.height, alignment: .topLeading)
                    .offset(x: wide ? list : 0)
                    .transition(unsafe reduceMotion ? AnyTransition.opacity.animation(NativeAgentMotion.quickCurve)
                        : AnyTransition.opacity.combined(with: .move(edge: .trailing)).animation(NativeAgentMotion.glideCurve))
                }
            }
            #if os(macOS)
            .onKeyPress(.escape) {
                guard open != nil else { return .ignored }
                close()
                return .handled
            }
            #endif
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            Button("Close", action: close).faceQuietButton()
            reading.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, NativeAgentSpacing.pageInset)
        .padding(.top, NativeAgentSpacing.sm)
        .accessibilityElement(children: .contain)
        .focusable()
        .focusEffectDisabled()
        .focused($reads)
        .onChange(of: open, initial: true) { if takesFocus() { reads = true } }
    }
}
