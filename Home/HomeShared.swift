import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

/// An explicit empty state until the destination builder supplies real screens.
struct FormuliveHomePendingView: View {
    let route: FormuliveHomeRoute
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: route.symbol)
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(route.tint)
            Text(route.title).font(.title2.weight(.semibold))
            Text("Cette rubrique n’est pas encore connectée.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { HomeBackground() }
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
// MARK: - Appearance
struct HomeBackground: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black
            RadialGradient(
                colors: [Color(red: 0.06, green: 0.14, blue: 0.18), .clear],
                center: .topLeading, startRadius: 0, endRadius: 550
            )
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
@MainActor
enum HomeHaptics {
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static let navigationGenerator = UIImpactFeedbackGenerator(style: .soft)
    private static var lastTick = -Double.infinity

    static func selection() {
        selectionGenerator.selectionChanged()
    }

    static func navigation() {
        navigationGenerator.impactOccurred()
    }

    static func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastTick >= 0.085 else { return }
        lastTick = now
        selection()
    }
}

extension Binding where Value: Equatable {
    @MainActor
    var homeHapticSelection: Binding<Value> {
        Binding(get: { self.wrappedValue }, set: { value in
            guard value != self.wrappedValue else { return }
            HomeHaptics.selection()
            self.wrappedValue = value
        })
    }
}

struct HomeGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.homeConcentric) private var concentric
    let radius: CGFloat
    var clear = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Color(white: 0.09), in: shape)
                .overlay { shape.stroke(.white.opacity(0.12), lineWidth: 0.7) }
        } else if #available(iOS 26.0, *) {
            content.glassEffect(clear ? .clear : .regular, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
                .overlay { shape.stroke(.white.opacity(0.12), lineWidth: 0.7) }
        }
    }
    private var shape: AnyShape { homeCardShape(radius: radius, concentric: concentric) }
}
struct HomePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}
#Preview {
    HomeView()
}

/// Server lists future rounds with null keys until LiveTiming publishes them (API.md, `source="f1schedule"`), and `/v1/meetings`
/// returns them in the calendar shape (`name` instead of `meeting_name`). Non-optional fields would fail the whole array decode,
/// so rows with a null or missing key are dropped first.
nonisolated func droppingRowsWithNullKeys(_ data: Data, keys: [String]) -> Data {
    guard var rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return data }
    let before = rows.count
    rows.removeAll { row in keys.contains { row[$0] == nil || row[$0] is NSNull } }
    return rows.count == before ? data : ((try? JSONSerialization.data(withJSONObject: rows)) ?? data)
}

/// Grille des annuaires (pilotes, écuries, motoristes) sur l'écran intérieur du Duo.
enum HomeInnerGrid {
    static let spacing: CGFloat = 10
    static let columns = [GridItem(.adaptive(minimum: 260), spacing: spacing)]
}

/// Fond des fiches pilote / écurie / motoriste : courbes de niveau et halo aux couleurs de la fiche.
/// La couleur change progressivement (1,2 s) quand la fiche change de teinte.
struct HomeProfileBackdrop: View {
    let colour: Color
    /// Seconde teinte (drapeau, livrée…) : les courbes passent de `colour` en haut à gauche à `second` en bas à droite.
    var second: Color? = nil
    var blur: CGFloat = 0
    @State private var from: Color
    @State private var to: Color
    @State private var from2: Color
    @State private var to2: Color
    @State private var began = Date.distantPast
    private static let duration = 1.2

    init(colour: Color, second: Color? = nil, blur: CGFloat = 0) {
        self.colour = colour
        self.second = second
        self.blur = blur
        _from = State(initialValue: colour)
        _to = State(initialValue: colour)
        _from2 = State(initialValue: second ?? colour)
        _to2 = State(initialValue: second ?? colour)
    }

    private func progress(at date: Date) -> Double {
        let t = min(1, max(0, date.timeIntervalSince(began) / Self.duration))
        return t * t * (3 - 2 * t)
    }

    private func topo(_ colour: Color) -> some View {
        HomeTopoBackground(theme: HomeCountryTheme(code: "", primary: colour,
                                                   secondary: colour.mix(with: .black, by: 0.3), fontName: "", flag: ""),
                           speed: 0.4, levels: 14)
            .opacity(0.45)
    }

    var body: some View {
        TimelineView(.animation(paused: Date().timeIntervalSince(began) > Self.duration + 0.2)) { timeline in
            let p = progress(at: timeline.date)
            let one = from.mix(with: to, by: p)
            let two = from2.mix(with: to2, by: p)
            ZStack {
                Color.black
                topo(one)
                if second != nil {
                    topo(two).mask {
                        LinearGradient(colors: [.clear, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
                RadialGradient(colors: [one.opacity(0.30), .clear], center: .topTrailing, startRadius: 0, endRadius: 760)
                RadialGradient(colors: [two.opacity(0.18), .clear], center: .bottomLeading, startRadius: 0, endRadius: 620)
            }
        }
        .blur(radius: blur)
        .animation(.easeInOut(duration: 0.3), value: blur)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: [colour, second ?? colour]) { _, new in
            let p = progress(at: Date())
            from = from.mix(with: to, by: p)
            from2 = from2.mix(with: to2, by: p)
            to = new[0]
            to2 = new[1]
            began = Date()
        }
    }
}

extension View {
    func homeProfileBackground(_ colour: Color) -> some View { background { HomeProfileBackdrop(colour: colour) } }
}
