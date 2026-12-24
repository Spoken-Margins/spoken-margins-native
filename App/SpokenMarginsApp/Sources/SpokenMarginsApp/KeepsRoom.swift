import SwiftUI

/// A view that takes the room of `room` whether or not `content` is drawing anything, so a hint, status line or set of
/// buttons arriving on its own (a timer, the playhead, async work) never moves the controls beside it (#6479; the
/// owner, 2026-12-18: "never, ever have a button shift underneath someone's finger"). The room is laid out but never
/// drawn, heard by VoiceOver or tapped; `content` is drawn over it, centred unless `alignment` says otherwise. Give
/// `room` the largest thing `content` ever draws in that place.
struct KeepsRoom<Room: View, Content: View>: View {
    let alignment: Alignment
    let room: Room
    let content: Content

    init(alignment: Alignment = .center, @ViewBuilder room: () -> Room, @ViewBuilder content: () -> Content) {
        self.alignment = alignment
        self.room = room()
        self.content = content()
    }

    var body: some View {
        ZStack(alignment: alignment) {
            room
                .hidden()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            content
        }
    }
}
