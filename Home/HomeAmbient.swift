import SwiftUI

/// Fond vivant de l'accueil : carte topographique (shader Metal) aux couleurs du pays : le relief se déforme au hasard et réagit au toucher.
struct HomeAmbient: View {
    let theme: HomeCountryTheme
    @State private var from: HomeCountryTheme
    @State private var to: HomeCountryTheme
    @State private var morph = 1.0
    init(theme: HomeCountryTheme) { self.theme = theme; _from = State(initialValue: theme); _to = State(initialValue: theme) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || scenePhase == .background || ProcessInfo.processInfo.isLowPowerModeEnabled)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate - HomeTouchField.epoch
            AmbientCanvas(from: from, to: to, morph: morph, t: t)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: theme) { _, new in
            from = to; to = new; morph = 0
            withAnimation(.easeInOut(duration: 1.1)) { morph = 1 } // même durée que le changement de la carte
        }
    }
}

private struct AmbientCanvas: View, Animatable {
    var from: HomeCountryTheme
    var to: HomeCountryTheme
    var morph: Double
    var t: Double
    var animatableData: Double { get { morph } set { morph = newValue } }
    private var theme: (primary: Color, secondary: Color) {
        (from.primary.mix(with: to.primary, by: morph), from.secondary.mix(with: to.secondary, by: morph))
    }

    var body: some View {
        let theme = theme
        let touch = HomeTouchField.shared.packed
        // shader Metal (HomeShaders.metal) ; couleurs déjà interpolées entre l'ancien et le nouveau Grand Prix
        return Rectangle().fill(.black).visualEffect { content, proxy in
            content.colorEffect(ShaderLibrary.topoMap(.float2(proxy.size), .float(t), .color(theme.primary), .color(theme.secondary),
                                                      .float(0.5), .float(32), .floatArray(touch)))
        }
    }
}
