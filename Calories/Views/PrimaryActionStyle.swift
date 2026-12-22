import SwiftUI

private struct PrimaryActionStyle: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .buttonStyle(.glassProminent)
                .tint(colorScheme == .dark ? Color(white: 0.94) : Color.black.opacity(0.9))
        } else if #available(iOS 26.1, *) {
            content
                .buttonStyle(.glass(.clear))
                .tint(nil)
        } else {
            content
                .buttonStyle(.glass)
                .tint(nil)
        }
    }
}

private struct PrimaryActionLabel: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        if isEnabled {
            content.foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
        } else {
            content
        }
    }
}

extension View {
    func primaryActionLabel() -> some View {
        modifier(PrimaryActionLabel())
    }

    func primaryActionStyle() -> some View {
        modifier(PrimaryActionStyle())
    }
}
