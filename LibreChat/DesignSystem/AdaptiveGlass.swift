import SwiftUI

/// Glass takes on the colours of what lies behind it, and turns text inside it
/// from dark to light with them: for a moment nothing can be read. So the glass
/// lies behind a nearly solid backing, and the text on top knows neither. Grey
/// text on it is `Color.hint`, because `.secondary` is too faint there.
private struct AdaptiveGlassModifier<SurfaceShape: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: SurfaceShape

    @ViewBuilder
    func body(content: Content) -> some View {
        let backing = Color(uiColor: .secondarySystemGroupedBackground)
        if reduceTransparency {
            content
                .background(backing, in: shape)
                .overlay { shape.stroke(.primary.opacity(0.18), lineWidth: 1) }
        } else if #available(iOS 26.0, *) {
            content
                .background(backing.opacity(0.92), in: shape)
                .background { Color.clear.glassEffect(.regular, in: shape) }
        } else {
            content
                .background(backing.opacity(0.92), in: shape)
                .overlay { shape.stroke(.primary.opacity(0.12), lineWidth: 0.5) }
        }
    }
}

private struct AdaptiveSurfaceModifier<SurfaceShape: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: SurfaceShape

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(.background, in: shape)
                .overlay { shape.stroke(.primary.opacity(0.18), lineWidth: 1) }
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

private struct AdaptiveGlassButtonModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content.buttonStyle(.bordered)
        } else if #available(iOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

/// iOS 26 `.clear` Liquid Glass — more transparent than `.regular`, for
/// surfaces whose content should show through vividly (icon-bearing
/// dropdowns). Falls back identically to the regular helper.
@available(iOS 26.0, *)
private struct AdaptiveClearInteractiveGlassModifier<SurfaceShape: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: SurfaceShape
    var interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(.background, in: shape)
                .overlay { shape.stroke(.primary.opacity(0.18), lineWidth: 1) }
        } else {
            let glass: Glass = interactive ? Glass.clear.interactive() : .clear
            content.glassEffect(glass, in: shape)
        }
    }
}

extension Color {
    /// Text in an empty field and second to other text on glass. The system's
    /// own grey is too faint to read.
    static let hint = Color.primary.opacity(0.6)
}

extension View {
    func adaptiveGlass<S: Shape>(in shape: S) -> some View {
        modifier(AdaptiveGlassModifier(shape: shape))
    }

    @ViewBuilder
    func adaptiveClearGlass<S: Shape>(in shape: S, interactive: Bool = true) -> some View {
        if #available(iOS 26.0, *) {
            modifier(AdaptiveClearInteractiveGlassModifier(shape: shape, interactive: interactive))
        } else {
            modifier(AdaptiveGlassModifier(shape: shape))
        }
    }

    /// `.regular` Liquid Glass tinted with the theme's primary color — the
    /// white/black inversion in a true glass material (translucent, with the
    /// specular lensing and press response of iOS 26 glass).
    @ViewBuilder
    func adaptiveThemeTintedGlass<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26.0, *) {
            let glass = Glass.regular.tint(Color.primary).interactive()
            self.glassEffect(glass, in: shape)
        } else {
            self.background(Color.primary, in: shape)
        }
    }

    /// Under a soft edge the title changes its colour with the picture behind
    /// it and can end up white on white. The hard edge hides the picture.
    @ViewBuilder
    func readableTitleBar() -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            self
        }
    }

    /// A bar below something that scrolls. What scrolls below it fades out, so
    /// no line and no button looks out half cut from behind it. Not the bar of
    /// iOS 26: the screen no longer learns there that someone writes.
    func bottomBar(@ViewBuilder content: () -> some View) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            content().background {
                let color = Color(uiColor: .systemBackground)
                VStack(spacing: 0) {
                    LinearGradient(colors: [color.opacity(0), color], startPoint: .top, endPoint: .bottom)
                        .frame(height: 28)
                    color
                }
                .padding(.top, -20)
                .ignoresSafeArea(.container, edges: .bottom)
                .allowsHitTesting(false)
            }
        }
    }

    func adaptiveSurface<S: Shape>(in shape: S) -> some View {
        modifier(AdaptiveSurfaceModifier(shape: shape))
    }

    func adaptiveGlassButtonStyle() -> some View {
        modifier(AdaptiveGlassButtonModifier())
    }
}
