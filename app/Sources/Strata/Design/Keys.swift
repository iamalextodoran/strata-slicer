import AppKit
import SwiftUI

extension EnvironmentValues {
    /// Something covers this: a dialog, a question, the Connect screen or the welcome. The keyboard can't get to it.
    @Entry var isBehind = false
}

/// Goes before a button's looks. With Keyboard navigation on in System Settings, Tab gets to the button and Space presses it,
/// like in any Mac app. Clicks don't move the keyboard there.
struct Reach: PrimitiveButtonStyle {
    var radius: CGFloat = 10
    func makeBody(configuration c: Configuration) -> some View { Reachable(c: c, radius: radius) }

    private struct Reachable: View {
        let c: PrimitiveButtonStyleConfiguration, radius: CGFloat
        @Environment(\.isBehind) private var behind
        @Environment(\.isEnabled) private var enabled
        #if CHECKS
        // SwiftUI only trusts System Settings about Keyboard navigation, so with --tabs a click would get there too
        private static let interactions: FocusInteractions = MainWindow.pretendTabs ? .edit : .activate
        @FocusState private var on: Bool
        @State private var id = UUID()
        #else
        private static let interactions = FocusInteractions.activate
        #endif
        var body: some View {
            Button(c).focusable(false)
                .contentShape(.focusEffect, RoundedRectangle(cornerRadius: radius, style: .continuous)).focusable(enabled && !behind, interactions: Self.interactions)
                .onKeyPress(.space) { c.trigger(); return .handled }
            #if CHECKS
                .focused($on).background { GeometryReader { g in Color.clear.onChange(of: on) { if on { Focused.now = (id, g.frame(in: .global)) } else if Focused.now?.id == id { Focused.now = nil } } } }
                .onDisappear { if Focused.now?.id == id { Focused.now = nil } }
            #endif
        }
    }
}

#if CHECKS
/// Where the button is that has the keyboard, for the window checks.
@MainActor enum Focused { static var now: (id: UUID, frame: CGRect)? }
#endif

/// What the keys do in the dialog that's open.
@MainActor final class DialogKeys {
    static let shared = DialogKeys()
    /// Return.
    var confirm: (() -> Void)?
    /// Something typed in it would be lost.
    var isChanged: () -> Bool = { false }
    func clear() { confirm = nil; isChanged = { false } }
}
