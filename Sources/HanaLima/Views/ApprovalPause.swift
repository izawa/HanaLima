import SwiftUI

extension View {
    /// For the button that allows an AI's request: it can't be pressed in the first second of
    /// `request` on screen, so a click meant for what was there before doesn't allow it. Such a
    /// button has no Return shortcut either.
    func approvalPause(_ request: String) -> some View { modifier(ApprovalPause(request: request)) }
}

private struct ApprovalPause: ViewModifier {
    let request: String
    @State private var shown: String?

    func body(content: Content) -> some View {
        content
            .disabled(shown != request)
            .task(id: request) {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { shown = request }
            }
    }
}
