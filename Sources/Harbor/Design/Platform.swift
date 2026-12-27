import AppKit
import SwiftUI

// Small helpers around AppKit and sheets.
typealias PlatformColor = NSColor
let thisDevice = "this Mac"

/// Where row text starts after its icon, so separators line up with it.
let rowText: CGFloat = 62

enum Clipboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

extension Color {
    init(platform color: PlatformColor) {
        self.init(nsColor: color)
    }
    static func adaptive(_ light: PlatformColor, _ dark: PlatformColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
    }
}
extension PlatformColor {
    static func rgb(_ r: Double, _ g: Double, _ b: Double, _ alpha: Double = 1) -> PlatformColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}

extension Font {
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        return .system(size: size, weight: weight, design: design)
    }
}

extension EnvironmentValues {
    /// Full-height buttons for footers and main actions.
    @Entry var tall = false
}

extension View {
    /// Side margins of a page.
    func gutter(_ width: CGFloat) -> some View { padding(.horizontal, width) }
}

/// Publishes the available width as `compact`.
struct Measured: ViewModifier {
    @State private var width: CGFloat = 1000
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
        .environment(\.compact, width < 780)
    }
}

extension View {
    /// A sheet with its own scrolling and footer.
    @ViewBuilder func sheetFrame(_ width: CGFloat, _ height: CGFloat) -> some View {
        frame(width: width, height: height)
    }
    /// A sheet that is as tall as its content.
    @ViewBuilder func sheetFit(_ width: CGFloat, padding: CGFloat, height: CGFloat = 560, short: Bool = false)
        -> some View
    {
        self.padding(padding).frame(width: width).sheetSurface()
    }
    @ViewBuilder func checkStyle() -> some View {
        toggleStyle(.checkbox)
    }
    /// Actions under a sheet. They sit below a line.
    @ViewBuilder func sheetActions<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        VStack(spacing: 0) {
            self
            Divider()
            bar()
        }
    }
}

/// The largest sensible height for a tall sheet on the current screen.
@MainActor func screenHeight(_ low: CGFloat, _ high: CGFloat, margin: CGFloat) -> CGFloat {
    min(high, max(low, (NSScreen.main?.visibleFrame.height ?? 820) - margin))
}

/// Buttons in a row.
struct ActionBar<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(spacing: spacing) { content() }.environment(\.tall, true)
    }
}

/// A row with a label and its control.
struct Adaptive<Content: View>: View {
    var alignment: VerticalAlignment = .center
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(alignment: alignment, spacing: spacing) { content() }
    }
}

/// Pushes a row's control to the edge.
struct RowSpacer: View {
    var body: some View { Spacer(minLength: 0) }
}
struct RowWidth: ViewModifier {
    let width: CGFloat
    func body(content: Content) -> some View { content.frame(width: width) }
}
