import SwiftUI

/// Sprite en pixel art animé : les pixels `B/b/d/D` (et `T/t/Y` pour les rayures) prennent les couleurs de l'écurie, le reste est fixe.
/// Image fixe si « réduire les animations » est actif ou hors de l'écran.
struct HomePixelSprite: View {
    let frames: [[String]]
    let tint: Color
    var accent: Color? = nil
    var fps: Double = 5
    /// Numéro de course peint sur le carénage (voitures uniquement).
    var number: Int? = nil
    /// Couleur de la bande de flanc du pneu (gomme montée) ; nil = pneu d'origine.
    var rim: Color? = nil
    /// Voiture tournée vers la gauche.
    var mirrored = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @Environment(\.homeTilePressed) private var pressed

    private static let numberColumn = 94
    private static let numberRow = 23
    private static let digits: [Character: [String]] = [
        "0": ["111", "101", "101", "101", "111"], "1": ["010", "110", "010", "010", "111"],
        "2": ["111", "001", "111", "100", "111"], "3": ["111", "001", "111", "001", "111"],
        "4": ["101", "101", "111", "001", "001"], "5": ["111", "100", "111", "001", "111"],
        "6": ["111", "100", "111", "101", "111"], "7": ["111", "001", "010", "010", "010"],
        "8": ["111", "101", "111", "101", "111"], "9": ["111", "101", "111", "001", "111"],
    ]

    var rowsCount: Int { frames[0].count }
    var colsCount: Int { frames[0][0].count }

    private func colour(_ ch: Character) -> Color? {
        let accent = accent ?? tint.mix(with: .black, by: 0.5)
        if let rim {
            // Bande de flanc : l'anneau « i » du pneu (le moyeu et les rayons gardent leurs teintes).
            if ch == "i" { return rim }
        }
        switch ch {
        case "B": return tint
        case "b": return tint.mix(with: .white, by: 0.2)
        case "d": return tint.mix(with: .black, by: 0.22)
        case "D": return tint.mix(with: .black, by: 0.45)
        case "T": return accent
        case "t": return accent.mix(with: .white, by: 0.3)
        case "Y": return accent.mix(with: .black, by: 0.35)
        default:
            guard let c = HomeSprites.fixed[ch] else { return nil }
            return Color(red: c.0, green: c.1, blue: c.2)
        }
    }

    var body: some View {
        // pendant l'appui sur la tuile, le sprite s'emballe (roues, moteur, reflet de visière)
        let rate = pressed ? fps * 2.4 : fps
        TimelineView(.periodic(from: .now, by: 1 / rate)) { context in
            let index = reduceMotion || scenePhase == .background || frames.count < 2
                ? 0 : Int(context.date.timeIntervalSinceReferenceDate * rate) % frames.count
            Canvas { ctx, size in
                let rows = frames[index]
                // Pixel aligné sur la grille physique de l'écran : pas de jointures entre pixels.
                let px = floor(min(size.width / CGFloat(colsCount), size.height / CGFloat(rowsCount)) * displayScale) / displayScale
                let ox = ((size.width - px * CGFloat(colsCount)) / 2 * displayScale).rounded() / displayScale
                let oy = ((size.height - px * CGFloat(rowsCount)) * displayScale).rounded() / displayScale
                // Une seule case par suite de pixels identiques : ~8× moins de tracés que pixel par pixel.
                for (y, row) in rows.enumerated() {
                    let line = Array(row)
                    var x = 0
                    while x < line.count {
                        let ch = line[mirrored ? line.count - 1 - x : x]
                        var end = x + 1
                        while end < line.count, line[mirrored ? line.count - 1 - end : end] == ch { end += 1 }
                        if let c = colour(ch) {
                            ctx.fill(Path(CGRect(x: ox + CGFloat(x) * px, y: oy + CGFloat(y) * px,
                                                 width: px * CGFloat(end - x) + 0.01, height: px + 0.01)), with: .color(c))
                        }
                        x = end
                    }
                }
                if let number {
                    let ink: Color = tint.luminance > 0.6 ? .black : .white
                    let digits = String(number).compactMap { Self.digits[$0] }
                    let scale = 2
                    let width = digits.count * 4 * scale - scale
                    var left = (mirrored ? colsCount - 1 - Self.numberColumn : Self.numberColumn) - width / 2
                    for glyph in digits {
                        for (gy, row) in glyph.enumerated() {
                            for (gx, bit) in row.enumerated() where bit == "1" {
                                for dy in 0..<scale { for dx in 0..<scale {
                                    let x = left + gx * scale + dx, y = Self.numberRow + gy * scale + dy
                                    ctx.fill(Path(CGRect(x: ox + CGFloat(x) * px, y: oy + CGFloat(y) * px, width: px + 0.01, height: px + 0.01)), with: .color(ink))
                                } }
                            }
                        }
                        left += 4 * scale
                    }
                }
            }
        }
        .aspectRatio(CGFloat(colsCount) / CGFloat(rowsCount), contentMode: .fit)
        .scaleEffect(pressed && !reduceMotion ? 1.06 : 1, anchor: .bottomTrailing)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: pressed)
        .accessibilityHidden(true)
    }
}

extension Color {
    /// Luminance perçue (0…1) pour choisir une encre lisible dessus.
    var luminance: Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: nil)
        return Double(0.2126 * r + 0.7152 * g + 0.0722 * b)
    }
}
