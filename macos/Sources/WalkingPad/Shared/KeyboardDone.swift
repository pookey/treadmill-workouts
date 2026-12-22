import SwiftUI
#if os(iOS)
import UIKit
#endif

extension View {
    /// The iPhone's number pad has no key to put it away, and it covers the tab bar. Shows a Done button above the
    /// keyboard while it's open, and scrolling closes it too. Does nothing on the Mac.
    func keyboardDone() -> some View {
        #if os(iOS)
        modifier(KeyboardDone())
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct KeyboardDone: ViewModifier {
    @State private var open = false

    func body(content: Content) -> some View {
        content
            .scrollDismissesKeyboard(.immediately)
            // Not a keyboard toolbar: those don't always show in sheets and tabs.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if open {
                    HStack {
                        Spacer()
                        Button("Done", action: close).bold().buttonStyle(.borderedProminent).controlSize(.regular)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(.bar)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in open = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in open = false }
            .onDisappear(perform: close)
    }

    /// Ends the editing, which also saves what was typed.
    private func close() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}
#endif
