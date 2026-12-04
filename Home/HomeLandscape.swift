import SwiftUI

/// Silhouette plate du paysage du Grand Prix, au bas de la carte principale : ville, montagnes, forêt, collines ou dunes.
/// Trois plans (loin → proche), générés de façon déterministe à partir du code pays : le dessin ne bouge pas d'un lancement à l'autre.
struct HomeLandscape: View {
    enum Kind { case skyline, mountains, forest, hills, dunes }

    let code: String
    var location: String = ""
    var tint: Color = Color(red: 0.8, green: 0.35, blue: 0.4)
    var scroll: CGFloat = 0

    static func kind(_ code: String) -> Kind {
        switch code {
        case "AUS", "CHN", "KSA", "USA", "CAN", "MON", "AZE", "SGP", "QAT", "UAE", "MAS": return .skyline
        case "AUT", "MEX": return .mountains
        case "BEL", "ITA", "JPN": return .forest
        case "BRN", "NED": return .dunes
        default: return .hills // ESP, GBR, HUN, BRA, inconnu
        }
    }

    /// Nom canonique du lieu (sans accents ni casse) → clé de repère, si on en a dessiné un.
    static func landmarkKey(_ location: String) -> String? {
        let l = location.folding(options: .diacriticInsensitive, locale: nil).lowercased()
        let table: [(String, String)] = [
            ("melbourne", "melbourne"), ("shanghai", "shanghai"), ("suzuka", "suzuka"), ("sakhir", "sakhir"), ("bahrain", "sakhir"),
            ("jeddah", "jeddah"), ("miami", "miami"), ("montr", "montreal"), ("monaco", "monaco"), ("monte", "monaco"),
            ("barcelona", "barcelona"), ("catalunya", "barcelona"), ("spielberg", "spielberg"), ("silverstone", "silverstone"),
            ("spa", "spa"), ("budapest", "budapest"), ("zandvoort", "zandvoort"), ("monza", "monza"), ("madrid", "madrid"),
            ("baku", "baku"), ("singap", "singapore"), ("austin", "austin"), ("americas", "austin"), ("mexico", "mexico"),
            ("paulo", "saopaulo"), ("interlagos", "saopaulo"), ("vegas", "vegas"), ("lusail", "lusail"), ("losail", "lusail"),
            ("qatar", "lusail"), ("marina bay", "singapore"), ("kuala", "kualalumpur"), ("yas", "yas"), ("abu", "yas"),
        ]
        return table.first { l.contains($0.0) }?.1
    }

    /// Générateur pseudo-aléatoire stable (xorshift) amorcé par le code pays.
    private struct Rng {
        var s: UInt64
        mutating func next() -> Double {
            s ^= s << 13; s ^= s >> 7; s ^= s << 17
            return Double(s % 10_000) / 10_000
        }
    }

    var body: some View {
        Canvas { ctx, size in
            let kind = Self.kind(code)
            let seed = code.unicodeScalars.reduce(UInt64(88172645463325252)) { ($0 &* 31) &+ UInt64($1.value) }
            // brume d'horizon aux couleurs du pays
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [.clear, tint.opacity(0.22)]), startPoint: CGPoint(x: 0, y: size.height * 0.45), endPoint: CGPoint(x: 0, y: size.height)))
            let layers: [(base: CGFloat, height: CGFloat, color: Color)] = [
                (0.17, 0.15, tint.mix(with: .white, by: 0.35).opacity(0.14)),
                (0.09, 0.13, Color.black.opacity(0.24)),
                (0.0, 0.11, Color.black.opacity(0.40)),
            ]
            for (i, layer) in layers.enumerated() {
                var rng = Rng(s: seed &+ UInt64(i + 1) &* 7919)
                for _ in 0..<3 { _ = rng.next() }
                let top = size.height * (1 - layer.base) // ligne de pied du plan
                let h = size.height * layer.height
                let dx = -scroll * 0.04 * CGFloat(i + 1)
                var path = Path(), windows = Path()
                path.move(to: CGPoint(x: -40, y: size.height + 2))
                switch kind {
                case .skyline:
                    var x: CGFloat = -40
                    while x < size.width + 40 {
                        let w = CGFloat(10 + rng.next() * 20) * (1 + CGFloat(2 - i) * 0.1)
                        let bh = h * CGFloat(0.35 + rng.next() * 0.65)
                        path.addLine(to: CGPoint(x: x + dx, y: top - bh))
                        if rng.next() > 0.82 { // flèche
                            path.addLine(to: CGPoint(x: x + dx + w * 0.5 - 1, y: top - bh))
                            path.addLine(to: CGPoint(x: x + dx + w * 0.5, y: top - bh - h * 0.3))
                            path.addLine(to: CGPoint(x: x + dx + w * 0.5 + 1, y: top - bh))
                        }
                        path.addLine(to: CGPoint(x: x + w + dx, y: top - bh))
                        if i >= 1 { // fenêtres allumées
                            var wy = top - bh + 5
                            while wy < top - 3 {
                                var wx = x + dx + 3
                                while wx < x + dx + w - 4 {
                                    if rng.next() > 0.55 { windows.addRect(CGRect(x: wx, y: wy, width: 1.5, height: 2)) }
                                    wx += 4.5
                                }
                                wy += 5.5
                            }
                        }
                        x += w
                    }
                case .mountains:
                    var x: CGFloat = -40
                    while x < size.width + 80 {
                        let w = CGFloat(60 + rng.next() * 70)
                        let ph = h * CGFloat(0.5 + rng.next() * 0.9)
                        path.addLine(to: CGPoint(x: x + dx, y: top))
                        path.addLine(to: CGPoint(x: x + w * 0.5 + dx, y: top - ph))
                        path.addLine(to: CGPoint(x: x + w * 0.62 + dx, y: top - ph * 0.8))
                        x += w
                    }
                case .forest:
                    var x: CGFloat = -20
                    while x < size.width + 40 {
                        let w = CGFloat(12 + rng.next() * 12)
                        let th = h * CGFloat(0.45 + rng.next() * 0.55)
                        path.addLine(to: CGPoint(x: x + dx, y: top))
                        path.addLine(to: CGPoint(x: x + w * 0.5 + dx, y: top - th))
                        path.addLine(to: CGPoint(x: x + w + dx, y: top))
                        x += w * 0.8
                    }
                case .hills, .dunes:
                    let wave = CGFloat(kind == .dunes ? 170 : 120) * (1 + CGFloat(i) * 0.25)
                    let p1 = rng.next() * 6.28, p2 = rng.next() * 6.28
                    let amp = h * (kind == .dunes ? 0.55 : 0.8)
                    var x: CGFloat = -40
                    while x <= size.width + 40 {
                        let y = top - h * 0.5 - amp * 0.5 * (sin(Double((x + dx) / wave) * 6.28 + p1) + 0.5 * sin(Double((x + dx) / (wave * 0.37)) * 6.28 + p2)) / 1.5
                        path.addLine(to: CGPoint(x: x, y: y))
                        x += 6
                    }
                }
                path.addLine(to: CGPoint(x: size.width + 40, y: size.height + 2))
                path.closeSubpath()
                ctx.fill(path, with: .color(layer.color))
                ctx.fill(windows, with: .color(Color(red: 1, green: 0.85, blue: 0.55).opacity(i == 2 ? 0.30 : 0.16)))
            }
            // Repères propres au lieu du Grand Prix, devant les plans.
            if let key = Self.landmarkKey(location) {
                var pen = HomeLandmarkPen()
                HomeLandmarks.draw(key, &pen)
                let k = min(1.2, size.width / 360) * min(1, max(0.4, size.height / 320))
                let t = CGAffineTransform(a: k, b: 0, c: 0, d: -k, tx: size.width * 0.68 - scroll * 0.03, ty: size.height + 1)
                let shape = pen.path.applying(t)
                // liseré de lumière en haut à gauche : décalage clair sous la silhouette sombre, sans traits internes
                ctx.fill(shape.offsetBy(dx: -0.9, dy: -0.9), with: .color(tint.mix(with: .white, by: 0.55).opacity(0.38)))
                ctx.fill(shape, with: .color(Color(red: 0.05, green: 0.03, blue: 0.06).opacity(0.9)))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
