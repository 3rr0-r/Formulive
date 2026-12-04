import SwiftUI

/// Stylo à coordonnées « y vers le haut » (0 = sol, centré sur x = 0), pour dessiner des silhouettes de repères.
struct HomeLandmarkPen {
    var path = Path()
    typealias F = CGFloat
    mutating func box(_ x: F, _ w: F, _ h: F, y: F = 0) { path.addRect(CGRect(x: x - w / 2, y: y, width: w, height: h)) }
    /// Polygone à partir d'une liste x, y, x, y…
    mutating func poly(_ v: [F]) {
        guard v.count >= 4 else { return }
        path.move(to: CGPoint(x: v[0], y: v[1]))
        var i = 2
        while i + 1 < v.count { path.addLine(to: CGPoint(x: v[i], y: v[i + 1])); i += 2 }
        path.closeSubpath()
    }
    mutating func oval(_ x: F, _ y: F, _ rx: F, _ ry: F) { path.addEllipse(in: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2)) }
    mutating func circle(_ x: F, _ y: F, _ r: F) { oval(x, y, r, r) }
    mutating func line(_ x1: F, _ y1: F, _ x2: F, _ y2: F, _ w: F = 1.3) {
        let dx = x2 - x1, dy = y2 - y1, len = max(0.001, (dx * dx + dy * dy).squareRoot()), nx = -dy / len * w / 2, ny = dx / len * w / 2
        poly([x1 + nx, y1 + ny, x2 + nx, y2 + ny, x2 - nx, y2 - ny, x1 - nx, y1 - ny])
    }
    mutating func ring(_ x: F, _ y: F, _ r: F, _ w: F = 1.6) {
        path.addPath(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)).strokedPath(StrokeStyle(lineWidth: w)))
    }
    mutating func pine(_ x: F, _ h: F) {
        let w = h * 0.34
        poly([x - w, 0, x - w * 0.15, h * 0.4, x - w * 0.7, h * 0.4, x - w * 0.1, h * 0.72, x - w * 0.45, h * 0.72, x, h,
              x + w * 0.45, h * 0.72, x + w * 0.1, h * 0.72, x + w * 0.7, h * 0.4, x + w * 0.15, h * 0.4, x + w, 0])
    }
    mutating func turbine(_ x: F, _ h: F, _ angle: F) {
        line(x, 0, x, h, 1.6)
        circle(x, h, 1.8)
        for k in 0..<3 {
            let a = angle + CGFloat(k) * 2.094
            line(x, h, x + cos(a) * h * 0.55, h + sin(a) * h * 0.55, 1.1)
        }
    }
}

/// Silhouettes reconnaissables mais simplifiées, une par lieu de Grand Prix.
enum HomeLandmarks {
    static func draw(_ key: String, _ p: inout HomeLandmarkPen) {
        switch key {
        case "melbourne": // tour Eureka, Rialto, immeubles
            p.poly([-8, 0, 8, 0, 7, 62, 5, 66, 1, 66, 0, 84, -1, 66, -5, 66, -7, 62])
            p.poly([-34, 0, -20, 0, -20, 52, -34, 58]); p.box(-46, 10, 30); p.box(20, 14, 36); p.box(34, 10, 24); p.box(48, 12, 40)
        case "shanghai": // Perle de l'Orient, Jin Mao, Shanghai Tower, « décapsuleur »
            p.line(-28, 0, -28, 100, 2.6)                       // fût central
            p.line(-40, 0, -29, 48, 2.4); p.line(-16, 0, -27, 48, 2.4)  // jambes obliques jusqu'à la grande sphère
            p.circle(-28, 57, 10); p.circle(-28, 30, 5.5); p.circle(-28, 82, 6)
            p.box(-6, 14, 34); p.box(-6, 11, 18, y: 34); p.box(-6, 8, 16, y: 52); p.box(-6, 5, 14, y: 68); p.box(-6, 2, 10, y: 82)
            p.poly([8, 0, 24, 0, 22, 72, 17, 96, 12, 72])
            p.poly([30, 0, 46, 0, 46, 72, 41, 66, 35, 66, 30, 72])
        case "suzuka": // grande roue du circuit
            p.ring(0, 36, 30, 2); p.ring(0, 36, 3, 2)
            for k in 0..<10 { let a = CGFloat(k) * 0.628; p.line(0, 36, cos(a) * 30, 36 + sin(a) * 30, 0.9); p.circle(cos(a) * 30, 36 + sin(a) * 30, 2.4) }
            p.line(0, 36, -14, 0, 2); p.line(0, 36, 14, 0, 2)
            for (i, h) in [34, 44, 38, 50, 40].enumerated() { p.pine(-70 + CGFloat(i) * 13, CGFloat(h)) }
            for (i, h) in [40, 32, 46, 36].enumerated() { p.pine(46 + CGFloat(i) * 13, CGFloat(h)) }
        case "sakhir": // World Trade Center de Bahreïn : deux voiles reliées
            p.poly([-24, 0, -4, 0, -6, 52, -13, 70, -18, 52]); p.poly([4, 0, 24, 0, 18, 52, 13, 70, 6, 52])
            p.box(0, 20, 3, y: 28); p.box(0, 20, 3, y: 40); p.box(0, 19, 3, y: 52)
            p.box(-46, 10, 22); p.box(44, 12, 26); p.box(58, 8, 16)
        case "jeddah": // Jeddah Tower et minarets
            p.poly([-6, 0, 6, 0, 4, 84, 0, 110, -4, 84])
            p.box(-30, 8, 34); p.box(-42, 10, 24); p.box(30, 10, 28); p.box(42, 8, 40)
            p.box(-58, 3, 34); p.circle(-58, 38, 2.6); p.box(56, 3, 30); p.circle(56, 34, 2.6)
        case "miami": // palmiers et tours fines
            for (x, h, lean) in [(-40, 62, 6), (-6, 74, -5), (34, 56, 4)] as [(CGFloat, CGFloat, CGFloat)] {
                p.line(x, 0, x + lean, h, 2.4)
                for k in 0..<6 {
                    let a = CGFloat(k) * 1.047 + 0.3
                    p.line(x + lean, h, x + lean + cos(a) * 20, h + sin(a) * 9 - 7, 1.6)
                }
            }
            p.box(14, 9, 44); p.box(-24, 8, 36); p.box(54, 9, 30); p.box(66, 7, 22)
        case "montreal": // Biosphère, Place Ville Marie, 1000 de La Gauchetière, tour du Stade
            p.ring(-6, 26, 25, 2); p.ring(-6, 26, 13, 1.1); p.line(-31, 26, 19, 26, 1.1); p.line(-6, 1, -6, 51, 1.1)
            p.oval(-6, 26, 25, 9); p.oval(-6, 26, 0.1, 0.1)
            p.box(38, 16, 62); p.box(38, 7, 9, y: 62); p.line(38, 71, 38, 82, 1.1)
            p.box(60, 12, 50); p.poly([54, 50, 66, 50, 60, 66])
            p.poly([-62, 0, -56, 0, -42, 60, -48, 64]); p.oval(-66, 3, 14, 5)
        case "monaco": // le Rocher, le Palais et le port
            for i in 0..<8 { p.box(-60 + CGFloat(i) * 9, 8, 44 - CGFloat(i) * 4.5 + CGFloat((i * 7) % 5)) }
            p.box(-44, 6, 14, y: 38); p.poly([-47, 52, -41, 52, -44, 60])
            for (x, h) in [(14, 36), (46, 44), (72, 30)] as [(CGFloat, CGFloat)] {
                p.poly([x - 14, 0, x + 14, 0, x + 10, 6, x - 10, 6]); p.line(x, 6, x, h, 1.1)
                p.poly([x + 1, 10, x + 1, h - 2, x + 11, 10])
            }
        case "barcelona": // la Sagrada Família
            for (x, h) in [(-30, 40), (-18, 64), (-6, 72), (6, 72), (18, 64), (30, 40)] as [(CGFloat, CGFloat)] {
                p.poly([x - 4, 0, x + 4, 0, x + 3, h - 14, x, h, x - 3, h - 14]); p.circle(x, h - 12, 2.2)
            }
            p.poly([-5, 0, 5, 0, 4, 90, 0, 104, -4, 90]); p.box(0, 70, 8); p.line(0, 104, 0, 112, 1.2); p.line(-3, 108, 3, 108, 1.2)
        case "spielberg": // Alpes autrichiennes + clocher
            p.poly([-90, 0, -58, 56, -50, 48, -32, 78, -12, 40, -2, 48, 14, 24, 26, 0])
            p.poly([14, 0, 40, 40, 50, 30, 68, 0]); p.box(78, 9, 16); p.poly([73, 16, 83, 16, 78, 40]); p.circle(78, 22, 3.5)
        case "silverstone": // le « Wing », mâts d'éclairage
            p.poly([-56, 0, -56, 7, -34, 15, 0, 20, 34, 15, 56, 7, 56, 0]); p.box(-10, 9, 34); p.box(-10, 13, 4, y: 34)
            for x in [-84, 84, 100] as [CGFloat] { p.line(x, 0, x, 46, 1.4); p.box(x, 12, 5, y: 46) }
        case "spa": // forêt des Ardennes
            for (i, h) in [58, 72, 50, 80, 64, 90, 56, 70, 46, 62, 76, 52].enumerated() { p.pine(-80 + CGFloat(i) * 14, CGFloat(h)) }
            p.box(70, 8, 24); p.poly([66, 24, 74, 24, 70, 50])
        case "budapest": // Parlement
            p.box(0, 90, 20); p.box(0, 16, 14, y: 20); p.oval(0, 34, 9, 10); p.line(0, 42, 0, 64, 1.4)
            for x in [-22, -30, -38, -46, 22, 30, 38, 46] as [CGFloat] {
                p.box(x, 5, 28, y: 14); p.poly([x - 3, 42, x + 3, 42, x, 54])
            }
        case "zandvoort": // vieux moulins à vent
            for (x, h, k) in [(-30, 46, 1.0), (30, 36, 0.8)] as [(CGFloat, CGFloat, CGFloat)] {
                p.poly([x - 13 * k, 0, x + 13 * k, 0, x + 8 * k, h, x - 8 * k, h])
                p.poly([x - 10 * k, h, x + 10 * k, h, x, h + 12 * k]); p.box(x, 6 * k, 9 * k, y: 0)
                let hy = h - 2 * k, len = 38 * k
                p.circle(x, hy, 2.4 * k)
                for q in 0..<4 {
                    let a = CGFloat(q) * 1.5708 + 0.5236
                    let ex = x + cos(a) * len, ey = hy + sin(a) * len
                    p.line(x, hy, ex, ey, 1.6)
                    // voile : cadre fin sur le côté de chaque aile
                    let nx = -sin(a) * 7 * k, ny = cos(a) * 7 * k
                    p.poly([x + cos(a) * 8 * k, hy + sin(a) * 8 * k, ex, ey, ex + nx, ey + ny, x + cos(a) * 8 * k + nx, hy + sin(a) * 8 * k + ny])
                }
            }
        case "monza": // campanile et façade du Duomo
            p.box(-20, 40, 22); p.poly([-40, 22, 0, 22, -20, 34]); p.box(14, 9, 66); p.poly([9, 66, 19, 66, 14, 86]); p.box(14, 13, 3, y: 60)
            for (i, h) in [40, 54, 46].enumerated() { p.pine(44 + CGFloat(i) * 13, CGFloat(h)) }
        case "madrid": // Cuatro Torres
            p.box(-30, 17, 88); p.poly([-8, 0, 8, 0, 8, 100, -8, 104]); p.box(18, 17, 96); p.box(38, 17, 80)
            p.line(-30, 88, -30, 98, 1); p.line(18, 96, 18, 106, 1)
        case "baku": // Flame Towers
            for (x, h) in [(-20, 92), (0, 80), (20, 68)] as [(CGFloat, CGFloat)] {
                p.poly([x - 8, 0, x + 8, 0, x + 9, h * 0.45, x + 5, h * 0.78, x, h, x - 3, h * 0.78, x - 9, h * 0.45])
            }
            p.box(-52, 12, 26); p.oval(-52, 28, 7, 5); p.box(50, 10, 20); p.box(62, 8, 30)
        case "singapore": // Marina Bay Sands (trois tours + Sky Park) et Supertrees
            p.poly([-27, 0, -15, 0, -12, 54, -24, 54]); p.box(0, 12, 54); p.poly([15, 0, 27, 0, 24, 54, 12, 54])
            p.poly([-34, 54, 30, 54, 48, 62, 48, 65, 30, 59, -34, 59]); p.box(0, 70, 7)
            p.box(-44, 22, 6)
            for x in [-62, 64] as [CGFloat] {
                p.line(x, 0, x, 38, 3.4); p.oval(x, 46, 13, 5.5); p.line(x - 3, 30, x - 13, 44, 1.5); p.line(x + 3, 30, x + 13, 44, 1.5)
            }
        case "austin": // tour du COTA, Capitole, Frost Tower
            p.poly([-44, 0, -37, 0, -38, 64, -36, 72, -46, 72, -44, 64]); p.oval(-41, 68, 11, 3)
            p.box(-2, 36, 12); p.box(-2, 12, 12, y: 12); p.oval(-2, 28, 8, 9); p.line(-2, 36, -2, 48, 1.2)
            p.poly([24, 0, 40, 0, 40, 62, 36, 74, 28, 74, 24, 62]); p.box(54, 10, 34)
        case "mexico": // Popocatépetl, Ange de l'Indépendance, Torre Mayor
            p.poly([-92, 0, -46, 62, -40, 68, -34, 62, 18, 0]); p.circle(-41, 70, 5); p.circle(-38, 79, 6); p.circle(-31, 89, 7); p.circle(-22, 98, 6)
            p.box(44, 18, 6); p.box(44, 12, 6, y: 6); p.box(44, 5, 44, y: 12); p.circle(44, 62, 3); p.poly([36, 62, 52, 62, 44, 70])
            p.box(70, 15, 76)
        case "saopaulo": // pont Octávio Frias de Oliveira et immeubles
            p.line(-6, 0, 6, 88, 3); p.line(6, 0, -6, 88, 3); p.box(0, 150, 3, y: 4)
            for k in 0..<5 {
                let dx = 16 + CGFloat(k) * 13
                p.line(0, 76 - CGFloat(k) * 3, dx, 6, 0.8); p.line(0, 76 - CGFloat(k) * 3, -dx, 6, 0.8)
            }
            p.box(-70, 14, 46); p.box(-86, 12, 30); p.box(70, 14, 40); p.box(86, 10, 28)
        case "vegas": // Stratosphere, Sphere
            p.poly([-42, 0, -38, 0, -39, 76, -41, 76]); p.oval(-40, 80, 12, 4); p.box(-40, 10, 7, y: 82); p.line(-40, 89, -40, 112, 1.3)
            p.circle(10, 26, 26); p.box(10, 14, 4)
            p.box(46, 16, 52); p.poly([54, 0, 66, 0, 66, 44, 54, 56]); p.box(78, 10, 28)
        case "kualalumpur": // tours Petronas et tour de télécommunication
            for x in [-12, 12] as [CGFloat] {
                p.poly([x - 9, 0, x + 9, 0, x + 8, 52, x + 6, 64, x + 4, 80, x, 98, x - 4, 80, x - 6, 64, x - 8, 52])
            }
            p.box(0, 14, 4, y: 52); p.box(0, 14, 3, y: 46)
            p.box(-58, 6, 56); p.oval(-58, 60, 9, 4); p.line(-58, 62, -58, 86, 1.3)
            p.box(46, 10, 40); p.box(58, 9, 28)
        case "lusail": // tours de Lusail
            p.poly([-34, 0, -14, 0, -12, 74, -20, 98, -26, 72]); p.poly([2, 0, 22, 0, 24, 66, 16, 86, 10, 70])
            p.box(40, 10, 30); p.box(54, 8, 20)
        case "yas": // hôtel Yas Viceroy, Ferrari World, Capital Gate
            p.poly([-90, 0, -90, 6, -72, 20, -52, 26, -34, 20, -20, 6, -20, 0])
            p.poly([-12, 12, 8, 20, 28, 22, 48, 20, 66, 12, 66, 8, -12, 8]); p.box(-4, 3, 8); p.box(58, 3, 8)
            p.poly([78, 0, 90, 0, 94, 60, 82, 56])
        default: break
        }
    }
}
