import SwiftUI
import CoreMotion
import Observation

/// Ce que la carte principale montre pour un Grand Prix : habillage, nom, pays, lieu (pour le paysage).
struct HomeHeroContent: Equatable {
    var theme: HomeCountryTheme
    var title: String
    var country: String
    var location: String
}

/// Fond de la carte principale : dégradé + paysage + titre, vus à travers un verre cannelé.
/// `amount` (1 = verre épais, 0 = presque transparent) retombe après l'apparition ; `morph` (0 → 1) fait passer le contenu
/// de `from` à `to` à travers le verre, qui s'épaissit et accélère le temps du changement ; `tilt` déplace un reflet au repos.
struct HomeGlassBackdrop: View, Animatable {
    var from: HomeHeroContent
    var to: HomeHeroContent
    var morph: Double
    var amount: Double
    /// 0 → 1 sur ~2,6 s : l'effet de verre (épaisseur + vitesse) culmine quand le titre arrive, puis retombe lentement.
    var settle: Double = 1
    /// +1 : le nouveau Grand Prix arrive par la droite, -1 : par la gauche.
    var direction: Double = 1
    var basePhase: Double = 0
    var tilt: Double = 0
    var shift: CGFloat = 0
    /// 0…1 : carte comprimée en barre (le titre rétrécit et remonte).
    var compact: Double = 0
    var fluteWidth: CGFloat = 22
    /// Descente du titre (aperçu plein écran : sous la barre d'état).
    var drop: Double = 0

    var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, AnimatablePair<Double, Double>>> {
        get { AnimatablePair(AnimatablePair(amount, morph), AnimatablePair(settle, AnimatablePair(drop, compact))) }
        set {
            amount = newValue.first.first; morph = newValue.first.second; settle = newValue.second.first
            drop = newValue.second.second.first; compact = newValue.second.second.second
        }
    }

    private static let peak = 0.4
    /// Vitesse relative du verre : monte jusqu'à `peak`, puis décélère (quadratique) jusqu'à 0.
    private func glassSpeed(_ s: Double) -> Double {
        s < Self.peak ? s / Self.peak : pow(1 - (s - Self.peak) / (1 - Self.peak), 2)
    }
    /// Intégrale de glassSpeed (en unités de `s`), valant 0.4 à s = 1.
    private func glassTravel(_ s: Double) -> Double {
        if s < Self.peak { return s * s / (2 * Self.peak) }
        let u = (s - Self.peak) / (1 - Self.peak)
        return Self.peak / 2 + (1 - Self.peak) * (1 - pow(1 - u, 3)) / 3
    }

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                // les cannelures suivent la taille du titre (sinon il devient illisible en rétrécissant)
                let fitted = to.theme.titleSize(to.title, fitting: max(40, size.width - 44))
                let titleScale = fitted > 0 ? (fitted + (min(fitted, 30) - fitted) * compact) / fitted : 1
                let w = max(13, fluteWidth * titleScale), count = Int((size.width / w).rounded(.up)) // largeur continue : les cannelures rétrécissent avec la carte
                let burst = glassSpeed(settle)
                let thick = max(amount, burst * 0.95)
                let calm = 1 - 0.65 * compact // carte comprimée : l'effet de verre s'atténue pour que le paysage et le titre restent lisibles
                let squeeze = 1 - 0.42 * thick * calm
                // la grille accélère jusqu'à l'arrivée du titre puis décélère jusqu'à sa vitesse de croisière (3 cannelures en tout)
                let raw = basePhase + direction * 3 * glassTravel(settle) / 0.4
                let phase = CGFloat(raw - raw.rounded(.down))
                // le titre vient de très loin hors de la carte (et repart de même) ; le reste glisse un peu en fondu
                let far = (size.width + 160) * CGFloat(direction)
                // le titre apparaît / disparaît en fondu pendant son trajet
                func fade(_ x: Double) -> Double { let c = min(1, max(0, x)); return c * c * (3 - 2 * c) }
                let layers: [(ids: (Int, Int, Int), alpha: Double, dx: CGFloat, textDX: CGFloat, textAlpha: Double)] = morph < 0.999
                    ? [((10, 11, 12), 1 - morph, CGFloat(-direction * morph) * 70, -far * CGFloat(morph), fade((1 - morph) / 0.55)),
                       ((0, 1, 2), morph, CGFloat(direction * (1 - morph)) * 70, far * CGFloat(1 - morph), fade(morph / 0.55))]
                    : [((0, 1, 2), 1, 0, 0, 1)]
                for i in 0...(count + 1) {
                    let x0 = CGFloat(i - 1) * w + phase * w, cx = x0 + w / 2, strip = CGRect(x: x0, y: 0, width: w, height: size.height)
                    var c = ctx
                    c.clip(to: Path(strip))
                    c.translateBy(x: cx, y: 0)
                    c.scaleBy(x: squeeze, y: 1)
                    c.translateBy(x: -cx + shift, y: 0)
                    // dégradé unique aux couleurs interpolées : pas de fondu entre deux calques translucides (sinon la couleur « saute »)
                    if let bg = ctx.resolveSymbol(id: 1) { c.draw(bg, at: .zero, anchor: .topLeading) }
                    for layer in layers {
                        var l = c
                        l.opacity = layer.alpha
                        l.translateBy(x: layer.dx, y: 0)
                        if let land = ctx.resolveSymbol(id: layer.ids.2) { l.draw(land, at: .zero, anchor: .topLeading) }
                        if let text = ctx.resolveSymbol(id: layer.ids.0) {
                            var t = c
                            t.opacity = layer.textAlpha
                            t.translateBy(x: layer.textDX, y: 0)
                            t.draw(text, at: CGPoint(x: 22, y: 50 - 38 * compact + drop), anchor: .topLeading)
                        }
                    }
                    // reflet à gauche, ombre à droite de chaque cannelure
                    let gloss = Gradient(stops: [.init(color: .white.opacity((0.06 + 0.26 * thick) * calm), location: 0),
                                                 .init(color: .clear, location: 0.4),
                                                 .init(color: .black.opacity((0.05 + 0.2 * thick) * calm), location: 1)])
                    ctx.fill(Path(strip), with: .linearGradient(gloss, startPoint: CGPoint(x: x0, y: 0), endPoint: CGPoint(x: x0 + w, y: 0)))
                }
                // reflet au repos piloté par l'inclinaison du téléphone
                let centre = (0.5 + tilt * 0.55) * size.width, width = size.width * 0.3
                ctx.fill(Path(CGRect(x: centre - width, y: 0, width: width * 2, height: size.height)),
                         with: .linearGradient(Gradient(colors: [.clear, .white.opacity(0.07), .clear]),
                                               startPoint: CGPoint(x: centre - width, y: 0), endPoint: CGPoint(x: centre + width, y: 0)))
            } symbols: {
                let primary = from.theme.primary.mix(with: to.theme.primary, by: morph)
                let secondary = from.theme.secondary.mix(with: to.theme.secondary, by: morph)
                LinearGradient(colors: [primary.opacity(0.6), secondary.opacity(0.34), primary.opacity(0.06)],
                               startPoint: .topTrailing, endPoint: .bottomLeading)
                    .frame(width: geo.size.width, height: geo.size.height).tag(1)
                symbols(for: to, ids: (0, 1, 2), tint: secondary, size: geo.size)
                symbols(for: from, ids: (10, 11, 12), tint: secondary, size: geo.size)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func symbols(for content: HomeHeroContent, ids: (Int, Int, Int), tint: Color, size: CGSize) -> some View {
        let width = max(40, size.width - 44)
        VStack(alignment: .leading, spacing: 2) {
            let fitted = content.theme.titleSize(content.title, fitting: width)
            Text(content.title).font(content.theme.title(fitted + (min(fitted, 30) - fitted) * compact))
                .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.5)
            Text(content.country).font(.system(size: 20 - 7 * compact, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.85))
                .padding(.leading, 4)
        }
        .frame(width: width, alignment: .leading).tag(ids.0)
        HomeLandscape(code: content.theme.code, location: content.location, tint: tint)
            .frame(width: size.width, height: size.height).tag(ids.2)
    }
}

/// Anime l'apparition du verre (épais → léger) puis le changement de Grand Prix (accélération du verre + fondu des contenus).
struct HomeGlassHero: View {
    let content: HomeHeroContent
    let direction: Int
    let scroll: CGFloat
    var compact: Double = 0
    var drop: Double = 0
    /// Épaisseur minimale imposée de l'extérieur (ouverture de l'aperçu).
    var thickness: Double = 0
    @State private var from: HomeHeroContent
    @State private var to: HomeHeroContent
    @State private var morph = 1.0
    @State private var settle = 1.0
    @State private var morphDirection = 1.0
    @State private var amount: Double
    @State private var motion = HomeTilt()
    @State private var born = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    init(content: HomeHeroContent, direction: Int, scroll: CGFloat, compact: Double = 0,
         drop: Double = 0, startAmount: Double = 1, thickness: Double = 0) {
        self.content = content; self.direction = direction; self.scroll = scroll; self.compact = compact
        self.drop = drop; self.thickness = thickness; _amount = State(initialValue: startAmount)
        _from = State(initialValue: content); _to = State(initialValue: content)
    }

    /// Position de la grille (en cannelures) : rapide à l'apparition, puis très lente, toujours dans le même sens.
    private func glassPhase(_ date: Date) -> Double {
        let tau = max(0, date.timeIntervalSince(born)), slow = 1.1 / 16, boost = 0.825, decay = 1.2
        return (slow * tau + boost * decay * (1 - exp(-tau / decay))).truncatingRemainder(dividingBy: 1)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || scenePhase == .background)) { context in
            HomeGlassBackdrop(from: from, to: to, morph: morph, amount: max(amount, thickness, min(1, Double(scroll) / 320)), settle: settle,
                              direction: morphDirection, basePhase: reduceMotion ? 0 : glassPhase(context.date),
                              tilt: motion.roll, shift: 0, compact: compact, drop: drop)
        }
        .onAppear {
            motion.start()
            if reduceMotion { amount = 0.15 } else { withAnimation(.easeOut(duration: 2.2).delay(0.5)) { amount = 0.15 } }
        }
        .onDisappear { motion.stop() }
        .onChange(of: content) { old, new in
            // premier contenu compris : à l'ouverture de l'app, le titre arrive à travers le verre
            guard !reduceMotion else { from = new; to = new; morph = 1; return }
            // avant le calendrier, la carte n'a qu'un titre d'attente : rien à faire sortir
            from = old.location.isEmpty ? HomeHeroContent(theme: old.theme, title: "", country: "", location: "") : to
            to = new; morphDirection = direction >= 0 ? 1 : -1; morph = 0
            settle = 0
            withAnimation(.easeInOut(duration: 1.1)) { morph = 1 }
            withAnimation(.linear(duration: 2.6)) { settle = 1 }
        }
    }
}

/// Roulis du téléphone, normalisé entre -1 et 1 (inactif dans le simulateur).
@MainActor @Observable final class HomeTilt {
    var roll = 0.0
    @ObservationIgnored private let manager = CMMotionManager()
    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 30
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let roll = motion?.attitude.roll else { return }
            let v = (max(-0.6, min(0.6, roll)) / 0.6 * 50).rounded() / 50
            if v != self.roll { self.roll = v }
        }
    }
    func stop() { manager.stopDeviceMotionUpdates() }
}
