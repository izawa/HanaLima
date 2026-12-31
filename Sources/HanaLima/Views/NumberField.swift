import SwiftUI

/// Sends the number on Return or when the field is left, not while it is typed.
struct NumberField: View {
    let title: Text
    let value: Double
    let format: FloatingPointFormatStyle<Double>
    /// What to send for a number that was typed. Nil: the field goes back to the value.
    let fit: (Double) -> Double?
    let set: (Double) -> Void
    @State private var text = ""
    /// Also when it says the same as before: that may have been rounded.
    @State private var isEdited = false
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(text: Binding(get: { text }, set: { if $0 != text { (text, isEdited) = ($0, true) } })) { title }
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .focused($isFocused)
            .onSubmit(commit)
            .onChange(of: isFocused) { if !isFocused { commit() } }
            .onChange(of: value, initial: true) { if !isEdited { show(value) } }
    }

    private func commit() {
        guard isEdited, let number = try? Double(text, format: .number), let fitting = fit(number) else { return show(value) }
        set(fitting)
        show(fitting)
    }

    private func show(_ value: Double) {
        (text, isEdited) = (value.formatted(format), false)
    }
}
