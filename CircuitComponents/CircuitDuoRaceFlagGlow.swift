import SwiftUI
import UIKit

@available(iOS 27.1, *)
struct CircuitDuoRaceFlagGlow: UIViewRepresentable {
    let flag: CircuitRaceFlag?
    // Compatibilité avec les appels existants ; le halo suit désormais l'écran.
    let includesCamera: Bool

    func makeUIView(context: Context) -> CircuitDuoRaceFlagGlowView {
        CircuitDuoRaceFlagGlowView()
    }

    func updateUIView(_ view: CircuitDuoRaceFlagGlowView, context: Context) {
        view.configure(flag: flag)
    }

    static func dismantleUIView(_ view: CircuitDuoRaceFlagGlowView, coordinator: ()) {
        view.detachLight()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: CircuitDuoRaceFlagGlowView,
                      context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }
}

@available(iOS 27.1, *)
private struct CircuitDuoScreenLight: View {
    let flag: CircuitRaceFlag?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let colour = flag?.colour ?? .clear
        ZStack {
            // Aucun trait net : la source est floutée elle aussi.
            // ConcentricRectangle suit indépendamment les quatre coins
            // de la fenêtre, y compris l'asymétrie de l'écran extérieur.
            ConcentricRectangle()
                .stroke(colour.opacity(0.50), lineWidth: 18)
                .blur(radius: 18)
            ConcentricRectangle()
                .stroke(colour.opacity(0.24), lineWidth: 8)
                .blur(radius: 8)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(.easeInOut(duration: reduceMotion ? 0 : 0.3), value: flag)
    }
}

@available(iOS 27.1, *)
final class CircuitDuoRaceFlagGlowView: UIView {
    private var lightHost: UIHostingController<CircuitDuoScreenLight>?
    private var flag: CircuitRaceFlag?
    private var configured = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(flag: CircuitRaceFlag?) {
        if !configured || self.flag != flag {
            configured = true
            self.flag = flag
            lightHost?.rootView = CircuitDuoScreenLight(flag: flag)
        }
        setNeedsLayout()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { detachLight() }
        setNeedsLayout()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let window, let parent = window.rootViewController else { return }
        if lightHost?.parent !== parent { detachLight() }
        if lightHost == nil {
            let host = UIHostingController(rootView: CircuitDuoScreenLight(flag: flag))
            host.safeAreaRegions = []
            parent.addChild(host)
            host.view.backgroundColor = .clear
            host.view.isUserInteractionEnabled = false
            host.view.accessibilityElementsHidden = true
            parent.view.addSubview(host.view)
            host.didMove(toParent: parent)
            lightHost = host
        }
        // Toute la fenêtre, pas seulement le contenu hors de la toolbar.
        lightHost?.view.frame = parent.view.convert(window.bounds, from: window)
    }

    func detachLight() {
        guard let host = lightHost else { return }
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        lightHost = nil
    }
}
