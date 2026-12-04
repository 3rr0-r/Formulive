import SwiftUI

/// Vrai pour la mise en page deux colonnes (iPhone Duo) : les cartes suivent le rayon de l'écran moins leur marge.
private struct HomeConcentricKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var homeConcentric: Bool {
        get { self[HomeConcentricKey.self] }
        set { self[HomeConcentricKey.self] = newValue }
    }
}
/// Forme d'une carte : rayon fixe, ou concentrique au coin de l'écran (rayon de l'écran moins la marge).
func homeCardShape(radius: CGFloat, concentric: Bool) -> AnyShape {
    concentric ? AnyShape(ConcentricRectangle(corners: .concentric(minimum: .fixed(radius)), isUniform: false))
        : AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
}

/// Vrai pendant l'appui sur une tuile : le sprite de la tuile s'en sert pour réagir.
private struct HomeTilePressedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var homeTilePressed: Bool {
        get { self[HomeTilePressedKey.self] }
        set { self[HomeTilePressedKey.self] = newValue }
    }
}

/// Appui sur une tuile : elle s'enfonce un peu, un tic de retour haptique, et le sprite réagit (voir HomePixelSprite).
struct HomeTileStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .environment(\.homeTilePressed, configuration.isPressed)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.965 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
            .sensoryFeedback(.impact(weight: .light), trigger: configuration.isPressed) { _, pressed in pressed }
    }
}

/// Mouvement ambiant très discret d'une carte : la couleur de fond dérive lentement (`drift`) et une lumière fait le tour du bord.
/// Figé avec « réduire les animations », en économie d'énergie, app inactive ou carte hors de l'écran.
struct HomeTileAmbient: ViewModifier {
    let radius: CGFloat
    let tint: Color
    var phase: Double = 0
    var drift = true
    /// Faux : ni couleur propre ni lumière tournante (cartes qui doivent rester neutres sur le fond du Grand Prix).
    var enabled = true

    @State private var visible = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.homeConcentric) private var concentric

    @ViewBuilder func body(content: Content) -> some View {
        if enabled { animated(content) } else { content }
    }

    @ViewBuilder private func animated(_ content: Content) -> some View {
        let paused = reduceMotion || scenePhase == .background || !visible || ProcessInfo.processInfo.isLowPowerModeEnabled
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: paused)) { context in
            let t = paused ? 0 : context.date.timeIntervalSinceReferenceDate
            let a = t / 16 * 2 * .pi + phase
            content
                .background {
                    if drift {
                        LinearGradient(colors: [tint.opacity(0.20), tint.opacity(0.03)],
                                       startPoint: UnitPoint(x: 0.5 + 0.5 * cos(a), y: 0.5 + 0.5 * sin(a)),
                                       endPoint: UnitPoint(x: 0.5 - 0.5 * cos(a), y: 0.5 - 0.5 * sin(a)))
                    }
                }
                .overlay {
                    let border = AngularGradient(stops: [.init(color: .clear, location: 0),
                                                         .init(color: tint.mix(with: .white, by: 0.5).opacity(0.5), location: 0.07),
                                                         .init(color: .clear, location: 0.2)],
                                                 center: .center, angle: .degrees(t / 12 * 360 + phase * 57))
                    Group {
                        if concentric {
                            ConcentricRectangle(corners: .concentric(minimum: .fixed(radius)), isUniform: false).stroke(border, lineWidth: 1.2)
                        } else {
                            RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(border, lineWidth: 1.2)
                        }
                    }
                    .allowsHitTesting(false)
                }
        }
        .onScrollVisibilityChange { visible = $0 }
    }
}

/// Ouverture des rubriques (Pilotes, Écuries, Motoristes, Analyse) : l'écran monte depuis le bas.
/// Dernière position à l'écran de chaque tuile (et sa couleur) : l'ouverture d'une rubrique part de là.
/// Simple registre hors état SwiftUI : le mettre à jour pendant le défilement ne redessine rien.
@MainActor final class HomeTileFrames {
    static let shared = HomeTileFrames()
    private var frames: [HomeTarget: (frame: CGRect, tint: Color)] = [:]
    func set(_ target: HomeTarget, frame: CGRect, tint: Color) { frames[target] = (frame, tint) }
    func info(_ target: HomeTarget) -> (frame: CGRect, tint: Color)? { frames[target] }
}

/// Ouverture / fermeture d'une rubrique : une fenêtre (masque) grandit depuis la tuile jusqu'à l'écran, sans jamais déformer
/// le contenu (taille réelle, donc rien n'est rogné) ; le contenu monte du bas de la fenêtre pendant qu'elle s'ouvre.
struct HomeExpandTransition: Transition {
    let target: HomeTarget
    static let animation = Animation.spring(response: 0.5, dampingFraction: 0.9)

    func body(content: Content, phase: TransitionPhase) -> some View {
        let info = HomeTileFrames.shared.info(target)
        let hidden = !phase.isIdentity
        ZStack {
            content.offset(y: hidden ? 180 : 0)
        }
        .overlay { (info?.tint ?? .clear).opacity(hidden ? 0.5 : 0).allowsHitTesting(false) }
        .mask {
            GeometryReader { g in
                let f = g.frame(in: .global)
                let r = hidden ? (info?.frame ?? f) : f // sans tuile connue : simple fondu
                RoundedRectangle(cornerRadius: hidden ? 26 : 0, style: .continuous)
                    .frame(width: r.width, height: r.height)
                    .position(x: r.midX - f.minX, y: r.midY - f.minY)
            }
            .ignoresSafeArea()
        }
        .opacity(hidden ? 0 : 1)
    }
}

/// Couleur qui se fond progressivement quand elle change (un Canvas ne s'anime pas tout seul : on anime ses composantes).
struct HomeFadingColour<Content: View>: View, Animatable {
    var r: Double, g: Double, b: Double
    let content: (Color) -> Content

    init(_ colour: Color, @ViewBuilder content: @escaping (Color) -> Content) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(colour).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        (r, g, b) = (Double(red), Double(green), Double(blue))
        self.content = content
    }

    var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { .init(r, .init(g, b)) }
        set { r = newValue.first; g = newValue.second.first; b = newValue.second.second }
    }

    var body: some View { content(Color(red: r, green: g, blue: b)) }
}
