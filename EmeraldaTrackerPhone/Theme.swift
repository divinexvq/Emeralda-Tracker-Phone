import SwiftUI

enum Theme {
    static let bg = Color(red: 0.106, green: 0.161, blue: 0.110)
    static let sidebar = Color(red: 0.078, green: 0.122, blue: 0.086)
    static let surface = Color(red: 0.165, green: 0.239, blue: 0.173)
    static let surface2 = Color(red: 0.216, green: 0.314, blue: 0.227)
    static let line = Color(red: 0.776, green: 0.839, blue: 0.643).opacity(0.22)
    static let text = Color.white.opacity(0.94)
    static let muted = Color(red: 0.84, green: 0.89, blue: 0.78).opacity(0.78)
    static let faint = Color(red: 0.77, green: 0.83, blue: 0.72).opacity(0.55)
    static let up = Color(red: 0.55, green: 0.88, blue: 0.42)
    static let down = Color(red: 0.95, green: 0.32, blue: 0.22)
    static let gold = Color(red: 0.831, green: 0.894, blue: 0.706)
    static let goldDim = Color(red: 0.776, green: 0.839, blue: 0.643).opacity(0.22)
    static let ink = Color(red: 0.102, green: 0.149, blue: 0.094)
}

struct CardSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Theme.line, lineWidth: 1)
            )
    }
}

struct GoldButtonStyle: ButtonStyle {
    var enabled: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.ink.opacity(enabled ? 1 : 0.45))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Theme.gold.opacity(!enabled ? 0.35 : (configuration.isPressed ? 0.72 : 1)))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.surface2.opacity(configuration.isPressed ? 0.65 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Theme.line, lineWidth: 1)
            )
    }
}

extension View {
    func cardSurface() -> some View {
        modifier(CardSurface())
    }

    func figure(_ size: CGFloat, weight: Font.Weight = .regular) -> some View {
        font(.system(size: size, weight: weight)).monospacedDigit()
    }

}
