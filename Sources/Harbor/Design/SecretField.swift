import LocalAuthentication
import SwiftUI

/// Asks the person who owns this device to confirm with Touch ID, Face ID or the password.
enum Owner {
    static func confirm(_ reason: String) async throws -> Bool {
        let context = LAContext()
        var problem: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
            // Without a passcode there is nothing to ask for, and the device is open to anyone anyway.
            if problem?.code == LAError.passcodeNotSet.rawValue { return true }
            throw Problem("This device can’t confirm that it’s you. " + (problem?.localizedDescription ?? ""))
        }
        do { return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) } catch let error as LAError
            where [.userCancel, .appCancel, .systemCancel].contains(error.code)
        { return false }
    }
}

/// Whether a value may be shown without asking first.
struct SecretGate: Equatable {
    /// The value in the field started as a saved one. Editing it doesn't change that, only emptying the field does.
    private(set) var guarded: Bool
    init(_ value: String, saved: String) { guarded = !saved.isEmpty && value == saved }
    mutating func changed(to value: String, saved: String) {
        if value.isEmpty { guarded = false } else if !saved.isEmpty && value == saved { guarded = true }
    }
}

/// A hidden value that can be shown and copied.
struct SecretField: View {
    @Environment(\.scenePhase) private var phase
    let title: String
    let saved: String
    @Binding var text: String
    /// Confirming once is enough for both the key and the secret.
    @Binding var unlocked: Bool
    @Binding var issue: String
    @State private var shown = false
    @State private var copied = false
    @State private var asking = false
    @State private var gate: SecretGate
    init(_ title: String, text: Binding<String>, saved: String, unlocked: Binding<Bool>, issue: Binding<String>) {
        (self.title, self.saved) = (title, saved)
        (_text, _unlocked, _issue) = (text, unlocked, issue)
        _gate = State(initialValue: SecretGate(text.wrappedValue, saved: saved))
    }
    /// Lets a line end after any character, without a hyphen.
    static func wrapping(_ value: String) -> String { value.map(String.init).joined(separator: "\u{200B}") }
    private var visible: Bool { shown && !text.isEmpty && (!gate.guarded || unlocked) }
    var body: some View {
        HStack(spacing: 4) {
            Group {
                if visible {
                    // A text field hyphenates long keys and cuts them off, which shows characters that aren't there.
                    Text(Self.wrapping(text)).font(.ui(12.5, design: .monospaced)).fixedSize(horizontal: false, vertical: true).padding(.vertical, 8)
                        .accessibilityLabel(title).accessibilityValue(text)
                } else {
                    SecureField(title, text: $text)
                        #if os(iOS)
                        // Two hidden fields look like a sign-up form, and iOS would offer to fill in a new password.
                        .textContentType(.oneTimeCode)
                        #endif
                }
            }.textFieldStyle(.plain).technical().frame(maxWidth: .infinity, alignment: .leading)
            if !text.isEmpty {
                button(visible ? "Hide \(title)" : "Show \(title)", visible ? "eye.slash" : "eye") {
                    if visible { shown = false } else if await allowed() { shown = true }
                }
                button(copied ? "Copied" : "Copy \(title)", copied ? "checkmark" : "doc.on.doc") {
                    guard await allowed() else { return }
                    Clipboard.copy(secret: text.clean)
                    copied = true
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
        }.padding(.leading, Touch.size(10, 13)).padding(.trailing, 4).frame(minHeight: Touch.size(34, 44)).fieldSurface(Color.soft.opacity(0.75))
            .onChange(of: text) {
                gate.changed(to: text, saved: saved)
                if text.isEmpty { shown = false }
            }
            .onChange(of: saved) {
                shown = false
                gate = SecretGate(text, saved: saved)
            }
            .onChange(of: phase) { if phase == .background { (shown, unlocked) = (false, false) } }
    }
    private func button(_ label: String, _ icon: String, _ action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: {
            Image(systemName: icon).font(.ui(13)).foregroundStyle(Color.dim)
                .frame(width: Touch.size(28, 40), height: Touch.size(28, 44)).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(asking).help(label).accessibilityLabel(label)
    }
    private func allowed() async -> Bool {
        if !gate.guarded || unlocked { return true }
        asking = true
        defer { asking = false }
        issue = ""
        do { unlocked = try await Owner.confirm("show the API key and secret of your firewall") } catch { issue = error.localizedDescription }
        return unlocked
    }
}
