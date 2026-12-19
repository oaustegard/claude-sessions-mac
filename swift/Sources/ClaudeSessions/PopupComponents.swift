import SwiftUI
import SessionsCore

// Shared pieces of the popup: the colors of popup.css in light and dark, the
// state dot, and the small hover buttons. Colors follow the color scheme the
// view is drawn in, so the same code serves the live popup and the preview.

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xff) / 255,
                  green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255,
                  opacity: opacity)
    }
}

/// popup.css's custom properties for one color scheme.
struct Palette {
    let dark: Bool

    init(_ scheme: ColorScheme) { dark = scheme == .dark }

    var bg: Color { dark ? Color(hex: 0x242428) : Color(hex: 0xf8f8fa) }
    var fg: Color { dark ? Color(hex: 0xececf0) : Color(hex: 0x1c1c21) }
    var muted: Color { dark ? Color(hex: 0xa3a3ad) : Color(hex: 0x6a6a74) }
    var faint: Color { dark ? Color(hex: 0x75757f) : Color(hex: 0x9a9aa3) }
    var line: Color { dark ? .white.opacity(0.09) : .black.opacity(0.09) }
    var hover: Color { dark ? .white.opacity(0.065) : .black.opacity(0.05) }
    var press: Color { dark ? .white.opacity(0.11) : .black.opacity(0.09) }
    var chip: Color { dark ? .white.opacity(0.075) : .black.opacity(0.055) }
    var accent: Color { dark ? Color(hex: 0x6ea8fe) : Color(hex: 0x2563eb) }
    var banner: Color { dark ? Color(hex: 0xf59e0b, opacity: 0.16) : Color(hex: 0xf59e0b, opacity: 0.13) }

    var needs: Color { Color(hex: 0xf59e0b) }
    var error: Color { Color(hex: 0xef4444) }
    var done: Color { Color(hex: 0x22c55e) }
    var working: Color { Color(hex: 0x3b82f6) }
    var idle: Color { Color(hex: 0x9ca3af) }

    var needsText: Color { dark ? Color(hex: 0xfbbf24) : Color(hex: 0xa15c07) }
    var errorText: Color { dark ? Color(hex: 0xf87171) : Color(hex: 0xc42b2b) }
    var doneText: Color { dark ? Color(hex: 0x4ade80) : Color(hex: 0x15803d) }
}

/// The state dot of a session or subagent run. Ended is a hollow ring; working pulses.
struct StateDot: View {
    let state: SessionState
    var size: CGFloat = 9
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        let p = Palette(scheme)
        switch state {
        case .ended:
            Circle()
                .strokeBorder(p.faint, lineWidth: size < 8 ? 1.2 : 1.5)
                .frame(width: size, height: size)
        default:
            Circle()
                .fill(color(p))
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(state == .needs ? p.needs.opacity(0.22) : .clear)
                        .frame(width: size + 6, height: size + 6)
                )
                .opacity(state == .working && dim ? 0.45 : 1)
                .animation(state == .working && !reduceMotion
                           ? .easeInOut(duration: 0.8).repeatForever(autoreverses: true) : .default,
                           value: dim)
                .onAppear { if state == .working && !reduceMotion { dim = true } }
        }
    }

    private func color(_ p: Palette) -> Color {
        switch state {
        case .needs: return p.needs
        case .error: return p.error
        case .done: return p.done
        case .working: return p.working
        case .idle, .ended: return p.idle
        }
    }
}

/// Maps a subagent run's state to the dot it shows, as popup-view.js's AGENT_DOT does.
func agentDotState(_ state: String) -> SessionState {
    switch state {
    case "running": return .working
    case "needs": return .needs
    case "done": return .done
    case "failed": return .error
    case "stopped": return .ended
    default: return .idle
    }
}

/// A 22 pt (or custom) icon button that tints on hover, like the popup's row tools.
struct HoverIconButton: View {
    let symbol: String
    var help: String = ""
    var size: CGFloat = 22
    var weight: Font.Weight = .regular
    var emphasized = false
    var color: Color? = nil
    var reveal = false       // hidden until the pointer is over the row
    var revealed = true
    var ring = false         // the keyboard selection is on this button
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        let p = Palette(scheme)
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.6, weight: weight))
                .frame(width: size, height: size)
                .foregroundStyle(hovering ? p.fg : (color ?? (emphasized ? p.muted : p.faint)))
                .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? p.hover : .clear))
        }
        .buttonStyle(.plain)
        .opacity(reveal && !revealed ? 0 : 1)
        .navRing(ring)
        .onHover { hovering = $0 }
        .help(help)
    }
}

extension View {
    /// The outline the keyboard selection draws around a button.
    func navRing(_ on: Bool, radius: CGFloat = 5) -> some View {
        modifier(NavRing(on: on, radius: radius))
    }
}

private struct NavRing: ViewModifier {
    let on: Bool
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.overlay(RoundedRectangle(cornerRadius: radius).stroke(Palette(scheme).accent, lineWidth: 1.5).opacity(on ? 1 : 0))
    }
}

/// A blue text button, as the popup's "Install", "Add sound…" and "Open data folder".
struct TextLink: View {
    let title: String
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .foregroundStyle(Palette(scheme).accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
    }
}
