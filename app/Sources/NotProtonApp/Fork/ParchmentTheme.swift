// The Parchment look: ink on paper, flat printed parts, and Apple's Liquid Glass only on the large surfaces.
// Colours, the glass and flat modifiers, button and switch styles, the backdrop the glass bends, and the
// corner brackets. Why a fork file: upstream's views only get one-line hooks that call into here.
// [Claude Opus 5.5, 2026-12-12]

import SwiftUI

enum Parchment {
    static let ink = Color(red: 0x2F / 255, green: 0x2D / 255, blue: 0x27 / 255)
    static let paper = Color(red: 0xD4 / 255, green: 0xCE / 255, blue: 0xB4 / 255)
    static let lightPaper = Color(red: 0xF3 / 255, green: 0xEE / 255, blue: 0xD8 / 255)

    // The glass on the large surfaces. Why `.clear` with a faint tint: the user approved it over plain `.clear`
    // (flip `tinted` to compare) after seeing both side by side. [Claude Opus 5.5, 2026-12-12]
    static let tinted = true
    @available(macOS 26.0, *)
    static var glass: Glass { tinted ? .clear.tint(lightPaper.opacity(0.15)) : .clear }
}

// Liquid Glass on macOS 26 and later; a thin blur on macOS 15, which has no Liquid Glass. Why a fallback: the
// app still supports macOS 15. [Claude Opus 5.5, 2026-12-12]
struct ParchmentGlassLayer: View {
    var body: some View {
        if #available(macOS 26.0, *) {
            Color.clear.glassEffect(Parchment.glass, in: Rectangle())
        } else {
            Rectangle().fill(.ultraThinMaterial).overlay(Parchment.lightPaper.opacity(0.25))
        }
    }
}

// Tells upstream's StatusRow and the fork's hooks to draw the Parchment way. Off by default, so upstream's own
// RootView still looks as before. [Claude Opus 5.5, 2026-12-12]
extension EnvironmentValues {
    @Entry var parchment = false
}

extension View {
    // Glass on an empty layer behind the content, with an ink border. Why behind: content inside glassEffect
    // picked up the glass's edge shading, and the flat parts must stay flat. [Claude Opus 5.5, 2026-12-12]
    func parchmentGlass() -> some View {
        self.background { ParchmentGlassLayer() }
            .overlay(Rectangle().stroke(Parchment.ink, lineWidth: 1))
    }

    // Flat paper and flat ink boxes for the small parts: rows, buttons, switches. [Claude Opus 5.5, 2026-12-12]
    func parchmentPaper() -> some View {
        self.background(Parchment.lightPaper.opacity(0.5)).overlay(Rectangle().stroke(Parchment.ink, lineWidth: 1))
    }

    func parchmentInk() -> some View {
        self.background(Parchment.ink).overlay(Rectangle().stroke(Parchment.ink, lineWidth: 1))
    }
}

// A flat paper button with an ink border; prominent ones and pressed ones are solid ink. Disabled ones fade.
// [Claude Opus 5.5, 2026-12-12]
struct ParchmentButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let dark = prominent || configuration.isPressed
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .tracking(0.4)
            .foregroundStyle(dark ? Parchment.lightPaper : Parchment.ink)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(dark ? Parchment.ink : Parchment.lightPaper.opacity(0.5))
            .overlay(Rectangle().stroke(Parchment.ink, lineWidth: 1))
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.45)
    }
}

// The square switch from the approved mockup: an empty ink square when off, a light square on ink when on.
// [Claude Opus 5.5, 2026-12-12]
struct ParchmentToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        ZStack(alignment: on ? .trailing : .leading) {
            Rectangle().fill(on ? Parchment.ink : Parchment.lightPaper.opacity(0.5))
            Rectangle().fill(on ? Parchment.lightPaper : .clear)
                .overlay(Rectangle().stroke(on ? Parchment.lightPaper : Parchment.ink, lineWidth: 1))
                .frame(width: 12, height: 12).padding(3)
        }
        .frame(width: 38, height: 20)
        .overlay(Rectangle().stroke(Parchment.ink, lineWidth: 1))
        .contentShape(Rectangle())
        .opacity(isEnabled ? 1 : 0.45)
        .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { configuration.isOn.toggle() } }
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

// The button style upstream's StatusRow asks for: Parchment's when the environment says so, else the
// bordered styles StatusRow used before. Why a wrapper: StatusRow sets its style explicitly, so an
// environment style alone would never reach it. [Claude Opus 5.5, 2026-12-12]
struct StatusButtonStyle: PrimitiveButtonStyle {
    var prominent = false
    @Environment(\.parchment) private var parchment

    func makeBody(configuration: Configuration) -> some View {
        if parchment {
            Button(role: configuration.role, action: configuration.trigger) { configuration.label }
                .buttonStyle(ParchmentButtonStyle(prominent: prominent))
        } else if prominent {
            BorderedProminentButtonStyle().makeBody(configuration: configuration)
        } else {
            BorderedButtonStyle().makeBody(configuration: configuration)
        }
    }
}

// Same idea for StatusRow's switches. [Claude Opus 5.5, 2026-12-12]
struct StatusToggleStyle: ToggleStyle {
    @Environment(\.parchment) private var parchment

    func makeBody(configuration: Configuration) -> some View {
        if parchment {
            ParchmentToggleStyle().makeBody(configuration: configuration)
        } else {
            SwitchToggleStyle().makeBody(configuration: configuration)
        }
    }
}

// StatusRow's status mark: the coloured dot upstream draws, or Parchment's square (filled when things are
// fine, empty when something is missing, a bar through it when something is wrong). [Claude Opus 5.5, 2026-12-12]
struct StatusToneMark: View {
    let tone: StatusTone
    @Environment(\.parchment) private var parchment

    var body: some View {
        if parchment {
            ParchmentSquare(filled: tone == .ok, warning: tone == .warning || tone == .bad)
        } else {
            Image(systemName: tone.symbol)
                .font(.system(size: 8))
                .foregroundStyle(tone.color)
        }
    }
}

struct ParchmentSquare: View {
    var filled: Bool
    var warning = false
    var color = Parchment.ink

    var body: some View {
        Rectangle().fill(filled ? color : .clear)
            .overlay(Rectangle().stroke(color, lineWidth: 1))
            .overlay { if warning { Rectangle().fill(color).frame(height: 2) } }
            .frame(width: 9, height: 9)
    }
}

// Each StatusRow as a flat paper box when Parchment draws it; untouched otherwise. Hook: end of StatusRow.body.
// [Claude Opus 5.5, 2026-12-12]
struct StatusRowChrome: ViewModifier {
    @Environment(\.parchment) private var parchment

    func body(content: Content) -> some View {
        if parchment {
            content.padding(.horizontal, 10).padding(.vertical, 6).parchmentPaper()
        } else {
            content
        }
    }
}

// The faint grid and the thick ink rings, lines and blocks behind the glass. Why: glass over a plain colour
// has nothing to bend, so it would not read as glass. Sizes follow the window. [Claude Opus 5.5, 2026-12-12]
struct ParchmentBackdrop: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            var grid = Path()
            stride(from: 0, through: w, by: 32).forEach { grid.addRect(CGRect(x: $0, y: 0, width: 1, height: h)) }
            stride(from: 0, through: h, by: 32).forEach { grid.addRect(CGRect(x: 0, y: $0, width: w, height: 1)) }
            ctx.fill(grid, with: .color(Parchment.ink.opacity(0.16)))
            for (x, y, d) in [(0.2, -0.06, 0.3), (0.66, 0.05, 0.17), (0.34, 0.36, 0.36)] {
                ctx.stroke(Path(ellipseIn: CGRect(x: x * w, y: y * h, width: d * w, height: d * w)),
                           with: .color(Parchment.ink), lineWidth: 3)
            }
            for r in [CGRect(x: 0, y: 0.23 * h, width: w, height: 4), CGRect(x: 0.42 * w, y: 0, width: 4, height: h),
                      CGRect(x: 0.05 * w, y: 0.3 * h, width: 90, height: 90), CGRect(x: 0.85 * w, y: 0.27 * h, width: 40, height: 140),
                      CGRect(x: 0.82 * w, y: 0.55 * h, width: 60, height: 60)] {
                ctx.fill(Path(r), with: .color(Parchment.ink))
            }
        }
        .background(Parchment.paper)
        .ignoresSafeArea()
    }
}

// Ink corner brackets just outside a panel's frame. [Claude Opus 5.5, 2026-12-12]
struct ParchmentCorners: View {
    var body: some View {
        GeometryReader { g in
            Path { p in
                let w = g.size.width, h = g.size.height, l: CGFloat = 10, o: CGFloat = -5
                p.move(to: CGPoint(x: o, y: o + l)); p.addLine(to: CGPoint(x: o, y: o)); p.addLine(to: CGPoint(x: o + l, y: o))
                p.move(to: CGPoint(x: w - o - l, y: o)); p.addLine(to: CGPoint(x: w - o, y: o)); p.addLine(to: CGPoint(x: w - o, y: o + l))
                p.move(to: CGPoint(x: o, y: h - o - l)); p.addLine(to: CGPoint(x: o, y: h - o)); p.addLine(to: CGPoint(x: o + l, y: h - o))
                p.move(to: CGPoint(x: w - o - l, y: h - o)); p.addLine(to: CGPoint(x: w - o, y: h - o)); p.addLine(to: CGPoint(x: w - o, y: h - o - l))
            }
            .stroke(Parchment.ink, lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

// A glass panel with a flat ink title bar and corner brackets. [Claude Opus 5.5, 2026-12-12]
struct ParchmentPanel<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 13, weight: .medium)).tracking(1)
                .foregroundStyle(Parchment.lightPaper)
                .lineLimit(1)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Parchment.ink)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .parchmentGlass()
        .overlay(ParchmentCorners())
    }
}

// The grey of StatusRow's second lines: upstream's `.secondary`, or ink at three quarters under Parchment, where
// the system grey was too faint on paper. [Claude Opus 5.5, 2026-12-12]
struct StatusSecondaryStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
        environment.parchment ? AnyShapeStyle(Parchment.ink.opacity(0.75)) : AnyShapeStyle(HierarchicalShapeStyle.secondary)
    }
}
