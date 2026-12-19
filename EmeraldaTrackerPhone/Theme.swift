import SwiftUI

/// Emeralda palette. Token names are kept from the first version so every screen picks up
/// the new look; `gold` is the brand accent (emerald mint), `premium` is the real gold.
enum Theme {
    static let bg = Color(red: 0.039, green: 0.071, blue: 0.057)
    static let sidebar = Color(red: 0.027, green: 0.051, blue: 0.040)
    static let surface = Color(red: 0.071, green: 0.118, blue: 0.096)
    static let surface2 = Color(red: 0.102, green: 0.165, blue: 0.135)
    static let surface3 = Color(red: 0.137, green: 0.212, blue: 0.176)
    static let line = Color(red: 0.62, green: 0.95, blue: 0.78).opacity(0.11)
    static let lineStrong = Color(red: 0.62, green: 0.95, blue: 0.78).opacity(0.22)
    static let text = Color.white.opacity(0.95)
    static let muted = Color(red: 0.78, green: 0.88, blue: 0.83).opacity(0.74)
    static let faint = Color(red: 0.74, green: 0.85, blue: 0.80).opacity(0.48)
    static let up = Color(red: 0.31, green: 0.89, blue: 0.56)
    static let down = Color(red: 1.0, green: 0.42, blue: 0.42)
    static let gold = Color(red: 0.42, green: 0.93, blue: 0.64)
    static let goldDim = Color(red: 0.42, green: 0.93, blue: 0.64).opacity(0.14)
    static let premium = Color(red: 0.97, green: 0.80, blue: 0.36)
    static let ink = Color(red: 0.02, green: 0.07, blue: 0.045)

    static let accentGradient = LinearGradient(
        colors: [Color(red: 0.55, green: 0.98, blue: 0.74), Color(red: 0.16, green: 0.76, blue: 0.53)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let backdrop = LinearGradient(
        colors: [Color(red: 0.047, green: 0.094, blue: 0.072), bg],
        startPoint: .top,
        endPoint: .center
    )

    static func tone(_ value: Double) -> Color {
        if value > 0.004 { return up }
        if value < -0.004 { return down }
        return muted
    }
}

enum Motion {
    static let snappy = Animation.spring(response: 0.32, dampingFraction: 0.82)
    static let smooth = Animation.spring(response: 0.5, dampingFraction: 0.88)
    static let bouncy = Animation.spring(response: 0.38, dampingFraction: 0.62)
    static let quick = Animation.easeOut(duration: 0.16)
}

/// Ambient glow behind a screen: a soft emerald bloom at the top, so pages don't look flat.
struct ScreenBackground: View {
    var body: some View {
        ZStack(alignment: .top) {
            Theme.bg
            RadialGradient(
                colors: [Theme.gold.opacity(0.10), .clear],
                center: .init(x: 0.25, y: -0.05),
                startRadius: 10,
                endRadius: 620
            )
            RadialGradient(
                colors: [Color(red: 0.2, green: 0.6, blue: 0.9).opacity(0.05), .clear],
                center: .init(x: 0.95, y: 0.0),
                startRadius: 10,
                endRadius: 520
            )
        }
        .ignoresSafeArea()
    }
}

struct CardSurface: ViewModifier {
    var padding: CGFloat = 16
    var radius: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Theme.surface2.opacity(0.85), Theme.surface.opacity(0.92)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.10), Theme.line],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
            )
    }
}

/// Lifts a view a little and brightens its border while the pointer is over it.
struct HoverLift: ViewModifier {
    var scale: CGFloat = 1.012
    var lift: CGFloat = 2
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(hovering ? scale : 1)
            .offset(y: hovering ? -lift : 0)
            .shadow(color: .black.opacity(hovering ? 0.35 : 0), radius: hovering ? 18 : 0, y: hovering ? 10 : 0)
            .animation(Motion.snappy, value: hovering)
            .onHover { hovering = $0 }
    }
}

/// A hover-only background tint for rows and plain buttons.
struct HoverHighlight: ViewModifier {
    var radius: CGFloat = 10
    var color: Color = Color.white.opacity(0.045)
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(hovering ? color : .clear)
            )
            .animation(Motion.quick, value: hovering)
            .onHover { hovering = $0 }
    }
}

struct GoldButtonStyle: ButtonStyle {
    var enabled: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        PressableBody(configuration: configuration, enabled: enabled, prominent: true)
    }
}

struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressableBody(configuration: configuration, enabled: true, prominent: false)
    }
}

/// Plain button that springs on press and ticks. For icon buttons and links.
struct TapButtonStyle: ButtonStyle {
    var sound: SoundFX.Effect? = .tap

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(Motion.snappy, value: configuration.isPressed)
            .contentShape(Rectangle())
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed, let sound { SoundFX.shared.play(sound) }
            }
    }
}

private struct PressableBody: View {
    let configuration: ButtonStyleConfiguration
    let enabled: Bool
    let prominent: Bool
    @State private var hovering = false

    var body: some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(prominent ? Theme.ink.opacity(enabled ? 1 : 0.5) : Theme.text.opacity(enabled ? 1 : 0.5))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background {
                if prominent {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.accentGradient)
                        .opacity(enabled ? 1 : 0.35)
                        .brightness(hovering && enabled ? 0.06 : 0)
                        .shadow(color: Theme.gold.opacity(enabled && hovering ? 0.45 : 0.18), radius: hovering ? 12 : 6, y: 2)
                } else {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(hovering ? Theme.surface3 : Theme.surface2)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(prominent ? Color.white.opacity(0.25) : Theme.lineStrong, lineWidth: prominent ? 0.5 : 1)
            )
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(Motion.snappy, value: configuration.isPressed)
            .animation(Motion.quick, value: hovering)
            .onHover { hovering = $0 }
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed && enabled { SoundFX.shared.play(prominent ? .press : .tap) }
            }
    }
}

extension View {
    func cardSurface(padding: CGFloat = 16, radius: CGFloat = 16) -> some View {
        modifier(CardSurface(padding: padding, radius: radius))
    }

    func figure(_ size: CGFloat, weight: Font.Weight = .regular) -> some View {
        font(.system(size: size, weight: weight, design: .rounded)).monospacedDigit()
    }

    func hoverLift(scale: CGFloat = 1.012, lift: CGFloat = 2) -> some View {
        modifier(HoverLift(scale: scale, lift: lift))
    }

    func hoverHighlight(radius: CGFloat = 10, color: Color = Color.white.opacity(0.045)) -> some View {
        modifier(HoverHighlight(radius: radius, color: color))
    }
}
