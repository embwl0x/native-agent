import NativeAgentShared
import SwiftUI
// Blueprint: | `PhoneDrawerSlide.swift` | The conversation with its drawer beside it out of sight: both move together under the finger, and a touch on what is left of the conversation puts the drawer away |

struct PhoneDrawerSlide<Conversation: View>: View {
    @ViewBuilder let conversation: Conversation
    @State private var hasDrawer = false
    private let room = PhoneRoom.shared

    var body: some View {
        let slides = !room.showsDrawerColumn
        let isOpen = slides && room.isDrawerOpen
        let shown = slides ? min(max((room.isDrawerOpen ? room.drawerWidth : 0) + room.drawerDrag, 0), room.drawerWidth) : 0
        conversation
            .environment(\.layoutDirection, TranscriptDirection.layout)
            .accessibilityHidden(isOpen)
            .overlay {
                if isOpen {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { room.slideDrawer(open: false) }
                        .gesture(PhoneDrawerSwipe(opening: false))
                        .accessibilityElement()
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("Back to the conversation")
                }
            }
            .offset(x: PhoneDrawerSwipe.travel(shown))
            .overlay(alignment: TranscriptDirection.rightToLeft ? .trailing : .leading) {
                if slides, hasDrawer || shown > 0 {
                    PhoneDrawer()
                        .frame(width: room.drawerWidth)
                        .gesture(PhoneDrawerSwipe(opening: false))
                        .overlay(alignment: .trailing) {
                            Rectangle().fill(AlivePalette.hairline).frame(width: NativeAgentMobileTheme.Layout.hairline).ignoresSafeArea()
                        }
                        .environment(\.layoutDirection, TranscriptDirection.layout)
                        .offset(x: PhoneDrawerSwipe.travel(shown - room.drawerWidth))
                        .accessibilityHidden(!isOpen)
                        .accessibilityAction(.escape) { room.slideDrawer(open: false) }
                        .onAppear { hasDrawer = true }
                }
            }
            .environment(\.layoutDirection, .leftToRight)
    }
}
