import SwiftUI

/// Touchers récents sur l'écran : le fond topographique s'en sert pour s'emballer et onduler autour du doigt.
@MainActor final class HomeTouchField {
    static let shared = HomeTouchField()
    /// Le shader travaille en Float : le temps est relatif au lancement (les secondes depuis 2001 y perdent toute précision).
    static let epoch = Date.timeIntervalSinceReferenceDate
    static var now: Double { Date.timeIntervalSinceReferenceDate - epoch }
    private(set) var points: [(p: CGPoint, start: Double)] = []
    private var last: CGPoint?
    /// Point visqueux : suit le doigt avec un pas logarithmique (un geste rapide ne l'emporte presque pas plus loin).
    private var puck: CGPoint?
    func touch(_ finger: CGPoint) {
        var p = puck ?? finger
        let d = hypot(finger.x - p.x, finger.y - p.y)
        if d > 0 {
            let step = min(d, 5 * log(1 + d / 12))
            p = CGPoint(x: p.x + (finger.x - p.x) * step / d, y: p.y + (finger.y - p.y) * step / d)
        }
        puck = p
        if let last, hypot(p.x - last.x, p.y - last.y) < 36 { return }
        last = p
        points.append((p, Self.now))
        if points.count > 4 { points.removeFirst() }
    }
    func end() { last = nil; puck = nil }
    /// 4 touchers × (x, y, départ, force), pour le shader.
    var packed: [Float] {
        var out = [Float](repeating: 0, count: 16)
        for (i, tc) in points.enumerated() {
            out[i * 4] = Float(tc.p.x); out[i * 4 + 1] = Float(tc.p.y); out[i * 4 + 2] = Float(tc.start); out[i * 4 + 3] = 0.6
        }
        return out
    }
}

/// Fond « carte topographique » : courbes de niveau claires sur le fond sombre aux couleurs du Grand Prix. Le relief se déforme au hasard
/// (sommets qui apparaissent, fusionnent, se séparent) ; un toucher accélère la déformation autour du doigt et la fait onduler.
struct HomeTopoBackground: View {
    let theme: HomeCountryTheme
    var speed: Double = 1
    var levels: Double = 20
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || scenePhase == .background)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate - HomeTouchField.epoch
            let touch = HomeTouchField.shared.packed
            Rectangle().fill(.black).visualEffect { content, proxy in
                content.colorEffect(ShaderLibrary.topoMap(.float2(proxy.size), .float(t), .color(theme.primary), .color(theme.secondary),
                                                          .float(Float(speed)), .float(Float(levels)), .floatArray(touch)))
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Observe les doigts sans jamais gêner le défilement ni les taps : un reconnaisseur UIKit posé sur la fenêtre, simultané avec tous les autres.
struct HomeTouchObserver: UIViewRepresentable {
    /// Doigt posé (position dans la fenêtre) puis levé, quel que soit le geste qui s'en empare.
    var onDown: (CGPoint) -> Void = { _ in }
    var onUp: () -> Void = {}

    func makeUIView(context: Context) -> ObserverView { ObserverView() }
    func updateUIView(_ view: ObserverView, context: Context) { view.onDown = onDown; view.onUp = onUp }

    final class ObserverView: UIView, UIGestureRecognizerDelegate {
        private lazy var recognizer: UILongPressGestureRecognizer = {
            let r = UILongPressGestureRecognizer(target: self, action: #selector(handle(_:)))
            r.minimumPressDuration = 0
            r.cancelsTouchesInView = false
            r.delaysTouchesBegan = false
            r.delegate = self
            return r
        }()
        private weak var host: UIWindow?
        var onDown: (CGPoint) -> Void = { _ in }
        var onUp: () -> Void = {}
        override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false }
        required init?(coder: NSCoder) { fatalError() }
        override func didMoveToWindow() {
            host?.removeGestureRecognizer(recognizer)
            host = window
            window?.addGestureRecognizer(recognizer)
        }
        @objc private func handle(_ r: UILongPressGestureRecognizer) {
            switch r.state {
            case .began: onDown(r.location(in: nil)); HomeTouchField.shared.touch(r.location(in: nil))
            case .changed: HomeTouchField.shared.touch(r.location(in: nil))
            default: onUp(); HomeTouchField.shared.end()
            }
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
