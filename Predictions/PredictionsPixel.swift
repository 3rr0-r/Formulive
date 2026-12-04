//
//  PredictionsPixel.swift
//  Formulive
//
//  Brique graphique pixel art du jeu : cadres crantés, icône d'envahisseur,
//  fond procédural (fixe ou animé, voir AppDebug) et casque personnalisable.
//

import SwiftUI

// MARK: - Style

extension Font {
    static func px(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font { .system(size: size, weight: weight, design: .monospaced) }
}

enum PPalette {
    static let panel = Color(red: 0.08, green: 0.09, blue: 0.20).opacity(0.95)
    static let edge = Color.white.opacity(0.28)
    static let ink = Color.white
    static let dim = Color.white.opacity(0.6)
    static let good = Color(red: 0.36, green: 0.92, blue: 0.52)
    static let warn = Color(red: 1.0, green: 0.78, blue: 0.25)
}

/// Rectangle aux coins en escalier (un « pixel » rogné à chaque angle).
struct PixelShape: Shape {
    var notch: CGFloat = 4
    func path(in r: CGRect) -> Path {
        let n = min(notch, r.width / 4, r.height / 4)
        var p = Path()
        p.addLines([
            CGPoint(x: n, y: 0), CGPoint(x: r.width - n, y: 0), CGPoint(x: r.width - n, y: n), CGPoint(x: r.width, y: n),
            CGPoint(x: r.width, y: r.height - n), CGPoint(x: r.width - n, y: r.height - n), CGPoint(x: r.width - n, y: r.height),
            CGPoint(x: n, y: r.height), CGPoint(x: n, y: r.height - n), CGPoint(x: 0, y: r.height - n),
            CGPoint(x: 0, y: n), CGPoint(x: n, y: n),
        ])
        p.closeSubpath()
        return p
    }
}

struct PCard: ViewModifier {
    var tint: Color = PPalette.edge
    var fill: Color = PPalette.panel
    /// Non nil : la carte remplit l'espace que son parent lui laisse (écran large), contenu aligné ainsi.
    var stretch: Alignment?
    var padding: CGFloat = 14
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: stretch == nil ? nil : .infinity, maxHeight: stretch == nil ? nil : .infinity, alignment: stretch ?? .center)
            .background(fill, in: PixelShape())
            .overlay(PixelShape().stroke(tint, lineWidth: 2))
    }
}
extension View {
    func pCard(tint: Color = PPalette.edge, fill: Color = PPalette.panel, stretch: Alignment? = nil, padding: CGFloat = 14) -> some View {
        modifier(PCard(tint: tint, fill: fill, stretch: stretch, padding: padding))
    }
}

struct PButtonStyle: ButtonStyle {
    var tint: Color = PPalette.good
    var filled = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.px(14))
            .foregroundStyle(filled ? Color.black : tint)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(filled ? tint : tint.opacity(0.15), in: PixelShape())
            .overlay(PixelShape().stroke(tint, lineWidth: 2))
            .offset(y: configuration.isPressed ? 2 : 0)
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

struct PBadge: View {
    let text: LocalizedStringKey
    var tint: Color = PPalette.warn
    var body: some View {
        Text(text).font(.px(10)).foregroundStyle(.black)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(tint, in: PixelShape(notch: 2))
    }
}

struct PTitle: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    var body: some View {
        Text(text).font(.px(12)).foregroundStyle(PPalette.dim).textCase(.uppercase).tracking(1)
    }
}

// MARK: - Icône d'envahisseur (menu du bas) et logo

enum PInvader {
    static let frames: [[String]] = [
        ["..#.....#..", "...#...#...", "..#######..", ".##.###.##.", "###########", "#.#######.#", "#.#.....#.#", "...##.##..."],
        ["..#.....#..", "#..#...#..#", "#.#######.#", "###.###.###", "###########", ".#########.", "..#.....#..", ".#.......#."],
    ]
}

/// Pixels dessinés avec la couleur de premier plan : suit la teinte du menu comme un SF Symbol.
struct PixelInvaderIcon: View {
    var frame = 0
    var body: some View {
        Canvas { ctx, size in
            let rows = PInvader.frames[frame]
            let px = floor(min(size.width / 11, size.height / 8))
            let ox = (size.width - px * 11) / 2, oy = (size.height - px * 8) / 2
            for (y, row) in rows.enumerated() {
                for (x, ch) in row.enumerated() where ch == "#" {
                    ctx.fill(Path(CGRect(x: ox + CGFloat(x) * px, y: oy + CGFloat(y) * px, width: px, height: px)), with: .foreground)
                }
            }
        }
        .aspectRatio(11.0 / 8.0, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

// MARK: - Fondu

/// Fondu enchaîné entre l'ancienne et la nouvelle valeur (un Canvas ne s'anime pas tout seul).
struct PFade<V: Equatable, Content: View>: View {
    let value: V
    var duration = 0.6
    @ViewBuilder let content: (V) -> Content
    @State private var old: V
    @State private var t = 1.0

    init(_ value: V, duration: Double = 0.6, @ViewBuilder content: @escaping (V) -> Content) {
        self.value = value; self.duration = duration; self.content = content
        _old = State(initialValue: value)
    }
    var body: some View {
        ZStack {
            if t < 1 { content(old) }
            content(value).opacity(t)
        }
        .onChange(of: value) { previous, _ in
            old = previous; t = 0
            Task { @MainActor in withAnimation(.easeInOut(duration: duration)) { t = 1 } }
        }
    }
}

extension Color {
    /// Même couleur, teinte décalée (0…1 du cercle chromatique).
    func hueShifted(_ delta: Double) -> Color {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0
        UIColor(self).getHue(&h, saturation: &s, brightness: &b, alpha: nil)
        return Color(hue: (Double(h) + delta).truncatingRemainder(dividingBy: 1), saturation: Double(s), brightness: Double(b))
    }
}

// MARK: - Fond

/// Ciel par bandes qui glisse doucement de teinte, étoiles qui brillent au hasard, ville en silhouette.
/// Fixe si « réduire les animations » est actif ou si l'option debug « fond fixe » est cochée.
struct PredictionsBackground: View {
    let tint: Color
    @AppStorage(AppDebug.Key.predStaticBackground) private var staticFlag = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var animated: Bool { !(APP_DEBUG && staticFlag) && !reduceMotion && scenePhase == .active }

    var body: some View {
        PFade(tint, duration: 0.8) { colour in
            if animated {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
                    PPixelScene(tint: colour, time: ctx.date.timeIntervalSinceReferenceDate)
                }
            } else {
                PPixelScene(tint: colour, time: 0)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

struct PPixelScene: View {
    let tint: Color
    let time: Double

    var body: some View {
        Canvas { ctx, size in
            let px: CGFloat = 6
            let cols = Int(size.width / px) + 1, rows = Int(size.height / px) + 1
            // La teinte oscille lentement vers sa voisine du cercle chromatique.
            let mood = tint.mix(with: tint.hueShifted(0.07), by: 0.5 + 0.5 * sin(time / 7))
            let base = mood.mix(with: Color(red: 0.03, green: 0.03, blue: 0.10), by: 0.82)
            for band in 0..<12 {
                let t = Double(band) / 11
                let c = base.mix(with: mood, by: 0.28 * t * t)
                let y0 = CGFloat(band) * size.height / 12
                ctx.fill(Path(CGRect(x: 0, y: y0, width: size.width, height: size.height / 12 + 1)), with: .color(c))
                if band > 0 {   // tramage à la limite des bandes
                    for x in stride(from: 0, to: cols, by: 2) {
                        ctx.fill(Path(CGRect(x: CGFloat(x) * px + (band % 2 == 0 ? px : 0), y: y0 - px, width: px, height: px)), with: .color(c))
                    }
                }
            }
            // étoiles : éclat bref et doux, période et phase propres à chacune
            for i in 0..<70 {
                let h = PRoster.hash("star\(i)")
                let x = CGFloat(Int(h % UInt64(cols))) * px, y = CGFloat(Int((h / 97) % UInt64(max(rows / 2, 1)))) * px
                let period = 7 + Double((h / 13) % 80) / 10
                let phase = Double((h / 7) % 100) / 100
                let shine = pow(max(0, sin(2 * .pi * (time / period + phase))), 3)
                let a = 0.25 + 0.75 * shine
                let star = Color.white.opacity(a)
                let s = px / 2
                ctx.fill(Path(CGRect(x: x, y: y, width: s, height: s)), with: .color(star))
                if shine > 0.7 {   // scintillement en croix
                    for (dx, dy) in [(-s, 0), (s, 0), (0, -s), (0, s)] {
                        ctx.fill(Path(CGRect(x: x + dx, y: y + dy, width: s, height: s)), with: .color(Color.white.opacity(shine * 0.6)))
                    }
                }
            }
            // ville en deux plans, qui défile lentement de droite à gauche (boucle sur une tuile)
            for layer in 0..<2 {
                let c = Color.black.opacity(layer == 0 ? 0.35 : 0.6)
                var blocks: [(x: Int, w: Int, h: UInt64, bh: Int)] = []
                var x = 0, seed = layer * 1000
                while x < cols + 12 {
                    let h = PRoster.hash("b\(seed)"); seed += 1
                    let w = 3 + Int(h % 5), bh = 3 + Int((h / 7) % (layer == 0 ? 14 : 8))
                    blocks.append((x, w, h, bh)); x += w
                }
                let tile = CGFloat(x) * px   // largeur d'une tuile
                let shift = CGFloat((time * (layer == 0 ? 2.5 : 5)).truncatingRemainder(dividingBy: Double(tile)))
                for copy in 0..<2 {
                    for b in blocks {
                        let bx = CGFloat(b.x) * px - shift + CGFloat(copy) * tile
                        if bx > size.width || bx + CGFloat(b.w) * px < 0 { continue }
                        ctx.fill(Path(CGRect(x: bx, y: CGFloat(rows - b.bh) * px, width: CGFloat(b.w) * px, height: CGFloat(b.bh) * px)), with: .color(c))
                        if layer == 1 {
                            for wy in stride(from: rows - b.bh + 1, to: rows - 1, by: 2) where (b.h + UInt64(wy)) % 3 == 0 {
                                ctx.fill(Path(CGRect(x: bx + px, y: CGFloat(wy) * px, width: px, height: px)), with: .color(PPalette.warn.opacity(0.55)))
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Casque

/// Casque pixel art (image 0 de `HomeSprites.helmet`) : coque monochrome, motif en couleur secondaire,
/// visière personnalisable avec un reflet qui la traverse (`animated`).
struct PHelmetView: View {
    let helmet: PHelmet
    var animated = false
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private static let frame = HomeSprites.helmet[0]
    private static let glass: Set<Character> = ["6", "a", "9", "7", "8"]

    /// Les rayures d'origine (T, t, Y) et les pièces rouge et crème de l'avant (0, 1, 2) prennent la teinte de la coque.
    private func colour(_ ch: Character) -> Color? {
        let shell = Color(pxHex: helmet.shell)
        switch ch {
        case "B", "T", "0", "2": return shell
        case "b", "t", "1": return shell.mix(with: .white, by: 0.2)
        case "d", "Y": return shell.mix(with: .black, by: 0.22)
        case "D": return shell.mix(with: .black, by: 0.45)
        default:
            if let ramp = helmet.visor.ramp {
                switch ch {
                case "6": return Color(pxHex: ramp[0])
                case "a": return Color(pxHex: ramp[1])
                case "9": return Color(pxHex: ramp[2])
                case "7": return Color(pxHex: ramp[3])
                case "8": return Color(pxHex: ramp[4])
                default: break
                }
            }
            guard let c = HomeSprites.fixed[ch] else { return nil }
            return Color(red: c.0, green: c.1, blue: c.2)
        }
    }
    private static let shellChars: Set<Character> = ["B", "b", "d", "D", "T", "t", "Y", "0", "1", "2"]

    var body: some View {
        if animated, !reduceMotion, scenePhase == .active {
            TimelineView(.animation(minimumInterval: 1.0 / 24)) { ctx in
                canvas(time: ctx.date.timeIntervalSinceReferenceDate)
            }
        } else {
            canvas(time: nil)
        }
    }

    private func canvas(time: Double?) -> some View {
        let rows = Self.frame
        let cols = rows[0].count
        // Reflet : une bande oblique qui passe sur la vitre toutes les 6 s, de la couleur claire de la visière.
        let sweep = time.map { ($0 / 6).truncatingRemainder(dividingBy: 1) * 1.8 - 0.3 }
        let shineColour = helmet.visor.ramp.map { Color(pxHex: $0[4]) } ?? .white
        let accent = Color(pxHex: helmet.accent)
        return Canvas { ctx, size in
            let raw = min(size.width / CGFloat(cols), size.height / CGFloat(rows.count))
            // Aligné sur les pixels de l'écran, sauf en très petit (sinon la taille tombe à 0).
            let px = raw * displayScale >= 1 ? floor(raw * displayScale) / displayScale : raw
            let ox = ((size.width - px * CGFloat(cols)) / 2 * displayScale).rounded() / displayScale
            let oy = ((size.height - px * CGFloat(rows.count)) / 2 * displayScale).rounded() / displayScale
            for (y, row) in rows.enumerated() {
                let line = Array(row)
                var x = 0
                while x < line.count {
                    let ch = line[x]
                    let special = Self.glass.contains(ch) || (helmet.sticker != .none && Self.shellChars.contains(ch))
                    var end = x + 1
                    if !special { while end < line.count, line[end] == ch { end += 1 } }
                    if var c = colour(ch) {
                        if helmet.sticker != .none, Self.shellChars.contains(ch), helmet.sticker.covers(x, y) {
                            c = ch == "d" || ch == "D" || ch == "Y" ? accent.mix(with: .black, by: 0.22) : accent
                        }
                        if let sweep, Self.glass.contains(ch) {
                            let d = (Double(x) / Double(cols)) + Double(y) / Double(rows.count) * 0.6 - 0.2
                            let k = max(0, 1 - abs(d - sweep) / 0.09)
                            if k > 0 { c = c.mix(with: shineColour, by: min(0.75, k * 0.9)) }
                        }
                        ctx.fill(Path(CGRect(x: ox + CGFloat(x) * px, y: oy + CGFloat(y) * px,
                                             width: px * CGFloat(end - x) + 0.01, height: px + 0.01)), with: .color(c))
                    }
                    x = end
                }
            }
        }
        .aspectRatio(CGFloat(cols) / CGFloat(rows.count), contentMode: .fit)
        .accessibilityHidden(true)
    }
}
