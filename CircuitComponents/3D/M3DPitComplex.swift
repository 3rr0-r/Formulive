//
//  M3DPitComplex.swift
//  Formulive
//
//  Garages de F1 ouverts sur la voie des stands (intérieur visible, la voiture peut y entrer) et matériel d'arrêt au stand.
//  Géométrie pure en repère de la scène (x est, y haut, z = -nord), un maillage par couleur nommée.
//  Aucun lettrage, aucun logo : seule la couleur d'écurie sert de liseré.
//

import Foundation
import UIKit
import simd

nonisolated enum M3DPitComplex {
    typealias V2 = SIMD2<Float>

    struct Bucket: Sendable {
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
    }

    /// Maillage par couleur. La clé est un nom de `palette` ou un liseré d'écurie `#RRGGBB`.
    struct Mesh: Sendable {
        var buckets: [String: Bucket] = [:]

        /// `inside` : un point à l'intérieur du solide, pour orienter la normale vers l'extérieur.
        mutating func quad(_ key: String, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, inside: SIMD3<Float>? = nil) {
            var (a, b, c, d) = (a, b, c, d)
            var normal = simd_cross(b - a, c - a)
            guard simd_length_squared(normal) > 1e-12 else { return }
            normal = simd_normalize(normal)
            if let inside, simd_dot(normal, (a + b + c + d) / 4 - inside) < 0 { swap(&b, &d); normal = -normal }
            var bucket = buckets[key] ?? Bucket()
            bucket.positions += [a, b, c, a, c, d]
            bucket.normals += Array(repeating: normal, count: 6)
            buckets[key] = bucket
        }

        /// Boîte posée : centre (x, z), bas `y`, axe long `u`, longueur le long de `u`, largeur en travers.
        mutating func box(_ key: String, centre: V2, y: Float, u: V2, length: Float, width: Float, height: Float, bottom: Bool = false) {
            let v = V2(-u.y, u.x)
            let hl = length / 2, hw = width / 2
            func corner(_ i: Float, _ j: Float, _ up: Float) -> SIMD3<Float> {
                let p = centre + u * (i * hl) + v * (j * hw)
                return SIMD3(p.x, y + up, p.y)
            }
            let inside = SIMD3<Float>(centre.x, y + height / 2, centre.y)
            let b = [corner(-1, -1, 0), corner(1, -1, 0), corner(1, 1, 0), corner(-1, 1, 0)]
            let t = [corner(-1, -1, height), corner(1, -1, height), corner(1, 1, height), corner(-1, 1, height)]
            for k in 0..<4 { quad(key, b[k], b[(k + 1) % 4], t[(k + 1) % 4], t[k], inside: inside) }
            quad(key, t[0], t[1], t[2], t[3], inside: inside)
            if bottom { quad(key, b[0], b[1], b[2], b[3], inside: inside) }
        }

        /// Cylindre vertical (pneus, extincteur).
        mutating func cylinder(_ key: String, centre: V2, y: Float, radius: Float, height: Float, sides: Int = 12) {
            let inside = SIMD3<Float>(centre.x, y + height / 2, centre.y)
            func ring(_ k: Int, _ up: Float) -> SIMD3<Float> {
                let a = Float(k) / Float(sides) * 2 * .pi
                return SIMD3(centre.x + cos(a) * radius, y + up, centre.y + sin(a) * radius)
            }
            for k in 0..<sides {
                quad(key, ring(k, 0), ring(k + 1, 0), ring(k + 1, height), ring(k, height), inside: inside)
                quad(key, SIMD3(centre.x, y + height, centre.y), ring(k, height), ring(k + 1, height), ring(k + 1, height), inside: inside)
            }
        }

        /// Disque vertical (feu) : centre, normale horizontale `facing`.
        mutating func disc(_ key: String, centre: SIMD3<Float>, facing: V2, radius: Float, sides: Int = 14) {
            let side = V2(-facing.y, facing.x)
            func ring(_ k: Int) -> SIMD3<Float> {
                let a = Float(k) / Float(sides) * 2 * .pi
                let w = side * (cos(a) * radius)
                return SIMD3(centre.x + w.x, centre.y + sin(a) * radius, centre.z + w.y)
            }
            let out = SIMD3<Float>(facing.x, 0, facing.y)
            for k in 0..<sides { quad(key, centre, ring(k), ring(k + 1), ring(k + 1), inside: centre - out) }
        }

        mutating func merge(_ other: Mesh) {
            for (key, bucket) in other.buckets {
                var mine = buckets[key] ?? Bucket()
                mine.positions += bucket.positions; mine.normals += bucket.normals
                buckets[key] = mine
            }
        }
    }

    /// Teintes (sRGB). Sombres sur fond sombre : les mêmes que celles des autres bâtiments, mais plus claires à l'intérieur.
    static let palette: [String: UInt32] = [
        "shell": 0x5C6168, "wall": 0xAEB3B8, "floor": 0x3A3D42, "roof": 0x4A4E54, "dark": 0x15171A,
        "door": 0x7C8288, "beam": 0x6A6F76, "line": 0xE8E8E2, "metal": 0x8A9096, "tyre": 0x0A0A0B,
        "soft": 0xD22B2B, "medium": 0xE6C21F, "hard": 0xE9E9E4, "jack": 0xE3A312, "extinguisher": 0xC4181B,
        "signalRed": 0x7A0F10, "signalGreen": 0x0F6A2E, "cart": 0x2A2C30,
        "glass": 0x1C252B, "deck": 0x7A7F85, "red": 0xB8232A, "gravel": 0xA89F8D, "duct": 0xA9AFB5, "mullion": 0x7E878B, "canopy": 0xE4E6E8,
        "solar": 0x1E2A44, "clad": 0x3C4650,
        "sand": 0xC8B590, "steel": 0x8E979E, "black": 0x1B1C1F, "blue": 0x2D5E8C, "orange": 0xD9732B
    ]
    /// Ordre de dessin fixe par couleur. Toutes passent dans la même passe transparente : à ordre égal, deux faces
    /// confondues de couleurs différentes s'échangeaient selon la caméra (scintillement). La première dessinée gagne.
    static func drawRank(_ key: String) -> Int32 {
        let order = ["canopy", "red", "dark", "lamp", "line", "duct", "mullion", "solar", "clad", "deck", "gravel",
                     "door", "beam", "metal", "jack", "cart", "tyre", "soft", "medium", "hard", "extinguisher",
                     "signalRed", "signalGreen", "sand", "steel", "black", "blue", "orange", "shell", "roof", "wall", "floor", "glass"]
        return Int32(order.firstIndex(of: key) ?? (key.hasPrefix("#") ? 2 : order.count))
    }
    /// Éclairage du plafond : toujours allumé, jamais éclairé par le soleil.
    static let emissive: Set<String> = ["lamp"]

    static func colour(_ key: String) -> UIColor {
        if key == "lamp" { return UIColor(red: 1, green: 0.96, blue: 0.86, alpha: 1) }
        var hex = palette[key] ?? 0x888888
        if key.hasPrefix("#"), let value = UInt32(key.dropFirst(), radix: 16) { hex = value }
        return UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    /// Un garage. `corners` : le rectangle du garage (4 points, repère de la scène) ; `front` : l'indice du bord tourné vers la voie.
    /// Largeur ~7 m, profondeur totale de 12 à 40 m : le local ouvert (« baie ») fait au plus 16 m, derrière : bureaux fermés.
    struct Garage: Sendable {
        var corners: [V2]
        var front: Int
        var floor: Float
        var base: Float
        var trim: String
    }
    struct Frame: Sendable {
        var origin: V2        // milieu du bord avant
        var across: V2        // unité, en travers
        var out: V2           // unité, du garage vers la voie
        var width: Float, depth: Float
        func point(_ l: Float, _ d: Float) -> V2 { origin + across * l - out * d }
    }
    static func frame(of garage: Garage) -> Frame? {
        let c = garage.corners
        guard c.count == 4 else { return nil }
        let p0 = c[garage.front], p1 = c[(garage.front + 1) % 4], p2 = c[(garage.front + 2) % 4], p3 = c[(garage.front + 3) % 4]
        let origin = (p0 + p1) / 2, back = (p2 + p3) / 2
        guard simd_distance(origin, back) > 0.5, simd_distance(p0, p1) > 0.5 else { return nil }
        let out = simd_normalize(origin - back)
        var across = p1 - p0
        across -= out * simd_dot(across, out)
        guard simd_length_squared(across) > 1e-6 else { return nil }
        return Frame(origin: origin, across: simd_normalize(across), out: out, width: simd_distance(p0, p1), depth: simd_distance(origin, back))
    }

    /// Le garage : sol, cloisons, fond, toit, façade à rideau relevé, plafonniers. Le toit est à part (`roof`) pour pouvoir être estompé.
    static func build(_ garage: Garage) -> (body: Mesh, roof: Mesh)? {
        guard let f = frame(of: garage), f.width > 4, f.depth > 6 else { return nil }
        var body = Mesh(), roof = Mesh()
        let W = f.width, D = f.depth, t: Float = 0.2, top: Float = 4.4, y0 = garage.floor
        // Le local ouvert ne dépasse pas 16 m ; le reste est un bloc fermé (bureaux, hospitalité).
        var bay = D > 17 ? max(15, D * 0.58) : D
        if D - bay < 3 { bay = D }
        func lbox(_ key: String, _ l0: Float, _ l1: Float, _ d0: Float, _ d1: Float, _ h0: Float, _ h1: Float, into mesh: inout Mesh) {
            mesh.box(key, centre: f.point((l0 + l1) / 2, (d0 + d1) / 2), y: y0 + h0, u: f.across, length: l1 - l0, width: d1 - d0, height: h1 - h0)
        }
        // Dalle jusqu'au sol naturel.
        body.box("floor", centre: f.point(0, D / 2), y: garage.base - 1.4, u: f.across, length: W, width: D, height: y0 - (garage.base - 1.4))
        // Cloisons latérales : claires côté local, tout le long.
        for side: Float in [-1, 1] {
            let l0 = side < 0 ? -W / 2 : W / 2 - t, l1 = side < 0 ? -W / 2 + t : W / 2
            lbox("wall", l0, l1, 0, bay, 0, top, into: &body)
            if bay < D { lbox("shell", l0, l1, bay, D, 0, top, into: &body) }
            // Plinthe sombre à l'intérieur.
            let p0 = side < 0 ? -W / 2 + t : W / 2 - t - 0.04, p1 = side < 0 ? -W / 2 + t + 0.04 : W / 2 - t
            lbox("dark", p0, p1, 0.3, bay, 0, 1.0, into: &body)
        }
        // Fond du local, avec la porte du bloc arrière.
        lbox(bay < D ? "wall" : "shell", -W / 2 + t, W / 2 - t, bay - t, bay, 0, top, into: &body)
        lbox("dark", -W / 2 + t, W / 2 - t, bay - t - 0.04, bay - t, 0, 1.0, into: &body)
        if bay < D {
            lbox("dark", -0.95, 0.95, bay - t - 0.05, bay - t - 0.01, 0, 2.3, into: &body)
            lbox("shell", -W / 2 + t, W / 2 - t, D - t, D, 0, top, into: &body)
        }
        // Façade : liseré d'écurie sous le caisson du rideau relevé ; ouverture de 3,45 m.
        lbox(garage.trim, -W / 2 + t, W / 2 - t, 0, 0.35, 3.45, 3.95, into: &body)
        lbox("wall", -W / 2 + t, W / 2 - t, 0, 0.35, 3.95, top, into: &body)
        lbox("door", -W / 2 + t + 0.1, W / 2 - t - 0.1, 0.35, 0.8, 3.05, 3.45, into: &body)
        // Poutres sous le toit et deux rampes de plafonniers.
        let beams = max(2, Int(bay / 4))
        for k in 1...beams {
            let d = bay * Float(k) / Float(beams + 1)
            lbox("beam", -W / 2 + t, W / 2 - t, d - 0.1, d + 0.1, top - 0.32, top, into: &body)
        }
        for l: Float in [-W / 4, W / 4] where bay > 4 {
            lbox("lamp", l - 0.16, l + 0.16, 1.2, bay - 1.2, top - 0.42, top - 0.34, into: &body)
        }
        // Emplacement de la voiture : cadre blanc de 2,4 × 5,8 m, museau vers la voie.
        let d0 = max(1.6, bay / 2 - 2.9), lw: Float = 0.09
        for (l0, l1, a, b) in [(-1.2, 1.2, d0, d0 + lw), (-1.2, 1.2, d0 + 5.8 - lw, d0 + 5.8), (-1.2, -1.2 + lw, d0, d0 + 5.8), (1.2 - lw, 1.2, d0, d0 + 5.8)] as [(Float, Float, Float, Float)] {
            lbox("line", l0, l1, a, b, 0, 0.014, into: &body)
        }
        // Dalle du toit du rez-de-chaussée.
        lbox("roof", -W / 2, W / 2, 0, D, top, top + 0.24, into: &body)
        return (body, roof)
    }

    /// Garages voisins et alignés : un seul bâtiment (les étages ne s'arrêtent pas entre deux écuries).
    static func rows(_ garages: [Garage]) -> [[Garage]] {
        var left = garages.compactMap { g in frame(of: g).map { (g, $0) } }
        var result: [[Garage]] = []
        while let seed = left.first {
            left.removeFirst()
            var group = [seed]
            var grew = true
            while grew {
                grew = false
                for (i, c) in left.enumerated().reversed() {
                    let near = group.contains { o in
                        let d = c.1.origin - o.1.origin
                        return simd_dot(c.1.out, o.1.out) > 0.9
                            && abs(simd_dot(d, o.1.out)) < 14 && abs(simd_dot(d, o.1.across)) < 45
                    }
                    if near { group.append(c); left.remove(at: i); grew = true }
                }
            }
            result.append(group.map(\.0))
        }
        return result
    }

    /// Bâtiment continu au-dessus d'une rangée de garages : comble les trous, étage vitré en ruban, toit-terrasse à
    /// bandeau rouge et blanc, groupes de ventilation, vigie vitrée à une extrémité.
    /// Bâtiment des stands générique (tous les circuits sauf le Hungaroring, modélisé à part).
    /// Relevés de mémoire d'architecture, pas de photogrammétrie : masse, nombre d'étages, teintes, toit et podium.
    struct Style: Sendable {
        var levels = 2                 // étages au-dessus des garages
        var level: Float = 3.8
        var body = "wall"              // rives de dalle, murs
        var glass = "glass"
        var accent: String? = nil      // filet sous la première dalle
        var terrace = false            // dernier étage : terrasse ouverte à gradins
        var seats = "duct"
        var stepBack: Float = 0        // retrait de chaque étage côté voie
        var roof = "canopy"
        var overhang: Float = 2.5      // débord du toit côté voie
        var wave: Float = 0            // vague du toit (Silverstone)
        var podium: Float? = 0.5       // position relative le long du bâtiment
        var podiumReach: Float = 4.5   // saillie du podium vers la voie (Monza : au-dessus de la piste)
        var tower: Float = 0           // tour vitrée au bout aval, hauteur au-dessus des garages
        var towerKey = "glass"

        static func forCircuit(_ name: String?) -> Style? {
            let n = (name ?? "").lowercased()
            func has(_ keys: String...) -> Bool { keys.contains { n.contains($0) } }
            if has("hungar", "budapest") { return nil }
            var s = Style()
            switch true {
            case has("silverstone"):
                s.levels = 3; s.overhang = 7; s.wave = 2.6; s.podium = 0.42; s.podiumReach = 6
            case has("monza"):
                s.levels = 2; s.terrace = true; s.seats = "red"; s.accent = "red"; s.podium = 0.5; s.podiumReach = 26
            case has("spa", "francorchamps"):
                s.levels = 3; s.stepBack = 1.2; s.podium = 0.82; s.podiumReach = 7
            case has("spielberg", "red bull ring"):
                s.levels = 2; s.roof = "steel"; s.overhang = 8; s.accent = "blue"; s.podium = 0.6
            case has("monaco"):
                s.levels = 1; s.body = "steel"; s.overhang = 1.5; s.podium = nil
            case has("bahrain", "sakhir"):
                s.levels = 2; s.body = "sand"; s.roof = "sand"; s.tower = 34; s.towerKey = "sand"; s.podium = 0.5
            case has("lusail", "losail", "qatar"):
                s.levels = 2; s.body = "sand"; s.tower = 26; s.podium = 0.55
            case has("yas", "abu dhabi"):
                s.levels = 2; s.terrace = true; s.overhang = 4; s.podium = 0.5
            case has("jeddah", "corniche"):
                s.levels = 3; s.body = "canopy"; s.terrace = true; s.podium = 0.5
            case has("las vegas"):
                s.levels = 4; s.body = "black"; s.glass = "black"; s.roof = "black"; s.terrace = true; s.seats = "steel"; s.overhang = 5
            case has("miami"):
                s.levels = 2; s.body = "canopy"; s.terrace = true; s.seats = "orange"; s.podium = 0.5
            case has("montr", "villeneuve"):
                s.levels = 3; s.terrace = true; s.overhang = 5; s.podium = 0.4
            case has("barcelona", "catalunya"):
                s.levels = 3; s.stepBack = 1.0; s.accent = "red"; s.tower = 18; s.podium = 0.5
            case has("shanghai"):
                s.levels = 3; s.roof = "steel"; s.overhang = 6; s.tower = 22; s.towerKey = "steel"; s.podium = 0.5
            case has("suzuka"):
                s.levels = 3; s.body = "canopy"; s.accent = "blue"; s.podium = 0.5
            case has("austin", "americas"):
                s.levels = 3; s.terrace = true; s.seats = "red"; s.overhang = 4; s.podium = 0.5
            case has("mexico", "rodr"):
                s.levels = 2; s.accent = "red"; s.terrace = true; s.podium = 0.5
            case has("paulo", "interlagos", "pace"):
                s.levels = 2; s.body = "canopy"; s.accent = "blue"; s.podium = 0.5
            case has("zandvoort"):
                s.levels = 2; s.terrace = true; s.seats = "orange"; s.podium = 0.5
            case has("singapore", "marina bay"):
                s.levels = 2; s.terrace = true; s.overhang = 4; s.podium = 0.5
            case has("baku"):
                s.levels = 2; s.body = "steel"; s.glass = "black"; s.podium = 0.5
            case has("madrid", "madring"):
                s.levels = 2; s.terrace = true; s.accent = "red"; s.podium = 0.5
            case has("melbourne", "albert park"):
                s.levels = 2; s.overhang = 3.5; s.podium = 0.5
            default:
                break
            }
            return s
        }
    }

    static func row(_ garages: [Garage], style: Style? = nil) -> Mesh? {
        let frames = garages.compactMap(frame(of:))
        guard frames.count == garages.count, let r = frames.first, frames.count > 0 else { return nil }
        let top: Float = 4.4, y0 = garages.map(\.floor).max() ?? 0, base = garages.map(\.base).min() ?? 0
        struct Item { var l0: Float, l1: Float, d: Float, depth: Float }
        let items = frames.map { f -> Item in
            let o = f.origin - r.origin, l = simd_dot(o, r.across)
            return Item(l0: l - f.width / 2, l1: l + f.width / 2, d: -simd_dot(o, r.out), depth: f.depth)
        }.sorted { $0.l0 < $1.l0 }
        let lmin = items.first!.l0, lmax = items.map(\.l1).max()!
        let dFront = items.map(\.d).reduce(0, +) / Float(items.count)
        // Toute la profondeur des cellules : sinon leurs blocs arrière dépassent derrière le toit, coupés aux trous entre écuries.
        let U = min(items.map(\.depth).max()!, 30)
        var m = Mesh()
        func box(_ key: String, _ l0: Float, _ l1: Float, _ d0: Float, _ d1: Float, _ h0: Float, _ h1: Float) {
            guard l1 > l0, d1 > d0, h1 > h0 else { return }
            m.box(key, centre: r.point((l0 + l1) / 2, (d0 + d1) / 2), y: y0 + h0, u: r.across, length: l1 - l0, width: d1 - d0, height: h1 - h0)
        }
        // Trous entre cellules : mur plein, façade comprise.
        var edge = lmin
        for it in items + [Item(l0: lmax, l1: lmax, d: 0, depth: 0)] {
            if it.l0 - edge > 0.05 {
                m.box("floor", centre: r.point((edge + it.l0) / 2, dFront + U / 2), y: base - 1.4, u: r.across,
                      length: it.l0 - edge, width: U, height: y0 - (base - 1.4))
                box("wall", edge, it.l0, dFront, dFront + U, 0, top + 0.24)
            }
            edge = max(edge, it.l1)
        }
        // Hungaroring (relevé Google Earth, ~30 vues) : `s` = mètres depuis l'extrémité nord-ouest (z le plus petit),
        // `d` = profondeur depuis les portes (négatif : vers la voie). Toit plat d'un bout à l'autre, quatre niveaux :
        // garages, deux terrasses à gradins rouges côté voie, niveau haut (vitré au sud-est, enclos techniques rouges au nord-ouest).
        let lowAtMin = r.across.y > 0
        let S = lmax - lmin
        func sbox(_ key: String, _ s0: Float, _ s1: Float, _ d0: Float, _ d1: Float, _ h0: Float, _ h1: Float) {
            let a = lowAtMin ? lmin + s0 : lmax - s1, b = lowAtMin ? lmin + s1 : lmax - s0
            box(key, max(lmin, a), min(lmax, b), dFront + d0, dFront + d1, h0, h1)
        }
        // Sans butée : le bout sud-est déborde au-delà du dernier garage.
        func xbox(_ key: String, _ s0: Float, _ s1: Float, _ d0: Float, _ d1: Float, _ h0: Float, _ h1: Float) {
            let a = lowAtMin ? lmin + s0 : lmax - s1, b = lowAtMin ? lmin + s1 : lmax - s0
            box(key, a, b, dFront + d0, dFront + d1, h0, h1)
        }
        // Masse simple : dalles, façades vitrées décalées des murs (jamais coplanaires), toit à débord, podium, tour.
        func generic(_ st: Style) {
            let back = U + 1.0, roofT: Float = 0.35
            sbox(st.body, 0, S, -1.2, back, top, top + 0.4)
            if let a = st.accent { sbox(a, 0, S, -1.28, -1.2, top + 0.08, top + 0.3) }
            var post: Float = 0.5
            while post < S { sbox(st.body, post, post + 0.3, -1.1, -0.8, 0, top); post += 7 }
            var y = top + 0.4
            var front: Float = -1.2
            for k in 0..<st.levels {
                front = -1.2 + Float(k) * st.stepBack
                let h = st.level - 0.3
                if st.terrace && k == st.levels - 1 {
                    // Terrasse : trois gradins, garde-corps vitré, salon vitré au fond.
                    for g in 0..<3 { let gd = front + 1.0 + Float(g) * 1.1
                        sbox(st.seats, 0, S, gd, gd + 1.1, y, y + 0.4 + Float(g) * 0.35) }
                    sbox(st.glass, 0, S, front + 0.05, front + 0.15, y, y + 1.1)
                    sbox(st.body, 0, S, front + 5.0, back, y, y + h)
                    sbox(st.glass, 0, S, front + 4.75, front + 4.9, y + 0.1, y + h - 0.1)
                } else {
                    sbox(st.body, 0, S, front + 0.6, back, y, y + h)
                    sbox(st.glass, 0, S, front + 0.3, front + 0.45, y + 0.1, y + h - 0.1)
                    var mull: Float = 1.6
                    while mull < S - 0.5 { sbox("mullion", mull, mull + 0.08, front + 0.12, front + 0.24, y, y + h); mull += 1.6 }
                    sbox(st.glass, 0, S, back + 0.1, back + 0.25, y + 0.1, y + h - 0.1)
                }
                sbox(st.body, 0, S, front, back + 0.4, y + h, y + st.level)        // dalle et rive
                y += st.level
            }
            // Toit : plat ou en vague, nervures transversales légères.
            let rd0 = front - st.overhang, rd1 = back + 0.8
            let n = st.wave > 0 ? 96 : 1
            func lift(_ s: Float) -> Float { st.wave > 0 ? st.wave * (0.5 - 0.5 * cos(2 * .pi * 3 * s / S)) : 0 }
            func p(_ s: Float, _ d: Float, _ h: Float) -> SIMD3<Float> {
                let q = r.point(lowAtMin ? lmin + s : lmax - s, dFront + d); return SIMD3(q.x, y0 + h, q.y)
            }
            for k in 0..<n {
                let a = S * Float(k) / Float(n), b = S * Float(k + 1) / Float(n)
                let (la, lb) = (y + lift(a), y + lift(b)), (ha, hb) = (la + roofT, lb + roofT)
                let inside = p((a + b) / 2, (rd0 + rd1) / 2, (la + hb) / 2)
                m.quad(st.roof, p(a, rd0, ha), p(b, rd0, hb), p(b, rd1, hb), p(a, rd1, ha), inside: inside)
                m.quad(st.roof, p(a, rd0, la), p(b, rd0, lb), p(b, rd1, lb), p(a, rd1, la), inside: inside)
                m.quad(st.roof, p(a, rd0, la), p(b, rd0, lb), p(b, rd0, hb), p(a, rd0, ha), inside: inside)
                m.quad(st.roof, p(a, rd1, la), p(b, rd1, lb), p(b, rd1, hb), p(a, rd1, ha), inside: inside)
                if st.wave > 0 { sbox(st.body, a, b, front + 0.6, back, y - 0.01, y + lift((a + b) / 2) - 0.02) }
            }
            for s in [Float(0), S] {
                let inside = p(s == 0 ? 0.5 : S - 0.5, (rd0 + rd1) / 2, y + lift(s) + roofT / 2)
                m.quad(st.roof, p(s, rd0, y + lift(s)), p(s, rd1, y + lift(s)), p(s, rd1, y + lift(s) + roofT), p(s, rd0, y + lift(s) + roofT), inside: inside)
            }
            var rib: Float = 4
            while rib < S - 2 { sbox("duct", rib, rib + 1.2, rd1 - 9, rd1 - 2, y + lift(rib) + roofT, y + lift(rib) + roofT + 0.9); rib += 23 }
            // Podium : plateau en saillie au premier étage, rive blanche, garde-corps vitré, fond sombre.
            if let pos = st.podium {
                let t = S * pos, y1 = top + 0.4 + st.level, ext = st.podiumReach
                sbox("dark", t - 4, t + 4, -1.2 - ext, -1.2, y1 - 0.45, y1)
                sbox("canopy", t - 4.1, t + 4.1, -1.3 - ext, -1.2 - ext, y1 - 0.6, y1 + 0.3)
                sbox("glass", t - 4, t + 4, -1.15 - ext, -1.05 - ext, y1 + 0.3, y1 + 1.2)
                if ext > 10 {                                                     // porte-à-faux : deux poutres sous le plateau
                    sbox("steel", t - 3.6, t - 3.0, -1.2 - ext, -1.2, y1 - 1.3, y1 - 0.45)
                    sbox("steel", t + 3.0, t + 3.6, -1.2 - ext, -1.2, y1 - 1.3, y1 - 0.45)
                }
            }
            // Tour au bout aval, côté paddock.
            if st.tower > 0 {
                let a = S + 0.5, b = S + 12.5, d0: Float = 2, d1: Float = 14
                xbox(st.towerKey, a, b, d0, d1, 0, top + st.tower)
                xbox(st.glass, a - 0.15, b + 0.15, d0 - 0.15, d1 + 0.15, top + st.tower - 7, top + st.tower - 1)
                xbox("canopy", a - 1.5, b + 1.5, d0 - 1.5, d1 + 1.5, top + st.tower, top + st.tower + 0.5)
            }
        }
        if let st = style { generic(st); return m }
        // Pseudo-aléatoire stable (même bâtiment à chaque chargement) : allées des gradins et machines du toit irrégulières.
        var seed: UInt32 = 0x9E3779B9
        func rnd() -> Float { seed = seed &* 1664525 &+ 1013904223; return Float(seed >> 8) / Float(1 << 24) }
        let L: Float = 3.7
        let f1 = top + 0.24, f2 = f1 + L, f3 = f2 + L, R = f3 + L
        let glazed = S * 0.70                        // début de l'étage vitré (sud-est)
        let back1 = U + 0.8, back2 = U + 1.6, back3 = U + 2.4   // façade paddock en surplomb croissant

        // Rez-de-chaussée : rive de dalle blanche et filet rouge, poteaux entre les garages.
        sbox("canopy", 0, S, -2.6, 0, top, f1)
        sbox("red", 0, S, -2.66, -2.6, top + 0.05, top + 0.2)
        var post: Float = 0.5
        while post < S { sbox("canopy", post, post + 0.3, -2.5, -2.2, 0, top); post += 7 }

        // Vague (relevé Apple Maps) : le bandeau blanc de façade court au-dessus de la 2e terrasse au nord-ouest, puis monte
        // en S jusqu'au toit à l'entrée de la partie vitrée. La masse du bâtiment reste à la même hauteur partout.
        let w1 = glazed, sweep: Float = 14, w0 = w1 - sweep
        func ease(_ s: Float) -> Float { let t = min(1, max(0, (s - w0) / sweep)); return t * t * (3 - 2 * t) }
        func pt(_ s: Float, _ d: Float, _ h: Float) -> SIMD3<Float> {
            let p = r.point(lowAtMin ? lmin + s : lmax - s, dFront + d); return SIMD3(p.x, y0 + h, p.y)
        }
        func band(_ key: String, _ d0: Float, _ d1: Float, lo: (Float) -> Float, hi: (Float) -> Float) {
            let n = 32
            for k in 0..<n {
                let a = w0 + sweep * Float(k) / Float(n), b = w0 + sweep * Float(k + 1) / Float(n)
                let (la, lb, ha, hb) = (lo(a), lo(b), hi(a), hi(b))
                guard ha > la + 0.01 || hb > lb + 0.01 else { continue }
                let inside = pt((a + b) / 2, (d0 + d1) / 2, (la + lb + ha + hb) / 4)
                m.quad(key, pt(a, d0, ha), pt(b, d0, hb), pt(b, d1, hb), pt(a, d1, ha), inside: inside)
                m.quad(key, pt(a, d0, la), pt(b, d0, lb), pt(b, d1, lb), pt(a, d1, la), inside: inside)
                m.quad(key, pt(a, d0, la), pt(b, d0, lb), pt(b, d0, hb), pt(a, d0, ha), inside: inside)
                m.quad(key, pt(a, d1, la), pt(b, d1, lb), pt(b, d1, hb), pt(a, d1, ha), inside: inside)
            }
        }
        let bandTop = { (s: Float) in f3 + 0.3 + (R - f3) * ease(s) }

        // Deux terrasses côté voie jusqu'à la vague : garde-corps, deux rangs de sièges rouges sur gradins, baie vitrée, salons.
        func terrace(_ y: Float, _ backFace: Float) {
            sbox("canopy", 0, w1, -2.6, -2.4, y, y + 1.05)                      // garde-corps blanc
            sbox("deck", 0, w1, -2.4, 2.4, y, y + 0.25)                         // premier gradin
            sbox("deck", 0, w1, -0.5, 2.4, y + 0.25, y + 0.6)                   // second gradin
            var s: Float = 0.8
            while s < w1 - 2 {
                let run = min(w1 - 0.8 - s, 9 + rnd() * 11)                      // blocs de sièges, allées de 1,2 m
                sbox("red", s, s + run, -2.1, -1.4, y + 0.25, y + 0.75)
                sbox("red", s, s + run, -0.3, 0.4, y + 0.6, y + 1.1)
                s += run + 1.2
            }
            sbox("glass", 0.2, w1, 2.4, 2.6, y + 0.6, y + L - 0.35)
            var mull: Float = 1.1
            while mull < w1 - 1 { sbox("mullion", mull, mull + 0.08, 2.3, 2.4, y + 0.6, y + L - 0.35); mull += 2.4 }
            sbox("wall", 0, S, 2.6, backFace - 0.3, y, y + L - 0.35)
            sbox("clad", 0, S, backFace - 0.3, backFace, y, y + L - 0.35)       // façade paddock : bardage sombre
            sbox("canopy", 0, S, -2.6, backFace + 0.2, y + L - 0.35, y + L)      // dalle blanche, rive visible des deux côtés
        }
        terrace(f1, back1)
        terrace(f2, back2)
        // Partie vitrée sud-est, niveaux 1 et 2 : vitrage en retrait, rive blanche épaisse au 1er, aileron gris au 2e.
        sbox("canopy", w1, S, -3.2, -2.4, f1 - 0.2, f1 + 0.6)
        sbox("duct", w1, S, -3.0, -2.4, f2 - 0.35, f2 + 0.25)
        sbox("duct", w1, S, -2.6, -2.4, f3 - 0.35, f3)
        for (y, gd) in [(f1, Float(-0.9)), (f2, Float(-1.4))] {
            sbox("wall", w1, S, gd + 0.2, 2.6, y, y + L - 0.35)
            sbox("glass", w1, S - 0.2, gd, gd + 0.2, y + 0.6, y + L - 0.35)
            var mg = w1 + 0.8
            while mg < S - 1 { sbox("mullion", mg, mg + 0.07, gd - 0.1, gd, y + 0.6, y + L - 0.35); mg += 1.55 }
        }

        // Façade paddock : poteaux rouges sur deux niveaux, plaques de secteur blanches.
        var col: Float = 6
        while col < S - 3 { sbox("red", col, col + 0.6, back1, back2 + 0.35, f1, f3); col += 14.5 }
        for k in 0..<6 {
            let c = S * (0.08 + 0.168 * Float(k))
            sbox("canopy", c, c + 1.6, U, U + 0.12, 1.6, 3.6)
            sbox("canopy", c, c + 1.6, back2, back2 + 0.12, f2 + 0.9, f2 + 2.9)
        }

        // Niveau haut, même hauteur sur toute la longueur. Bandeau blanc épais en façade voie : sur la 2e terrasse au
        // nord-ouest, au toit au sud-est, la vague entre les deux. Au nord-ouest, vitrage en retrait au-dessus du bandeau.
        sbox("canopy", 0, w0, -2.8, -2.2, f3 - 1.2, f3 + 0.3)
        band("canopy", -2.8, -2.2, lo: { bandTop($0) - 1.5 }, hi: bandTop)
        sbox("canopy", w1, S, -2.8, -2.2, R - 1.2, R + 0.3)
        sbox("glass", 0.2, w0, -1.6, -1.4, f3 + 0.3, R - 0.3)
        band("glass", -1.6, -1.4, lo: bandTop, hi: { _ in R - 0.3 })
        band("glass", -2.0, -1.8, lo: { _ in f3 }, hi: { bandTop($0) - 1.5 })
        sbox("glass", w1, S - 0.2, -2.0, -1.8, f3, R - 1.2)
        sbox("wall", 0, glazed, -1.4, 8.0, f3, R)
        sbox("canopy", 0, glazed, -1.7, 8.0, R - 0.3, R + 0.05)                   // rive de toit fine au-dessus du vitrage
        sbox("canopy", 0, glazed, back3 - 0.3, back3, R - 1.2, R + 0.3)            // bandeau arrière
        // Écrans géants sombres : deux sur le bandeau bas, un au pied de la vague devant le vitrage.
        for f: Float in [0.27, 0.54] { sbox("dark", S * f, S * f + 7, -3.3, -2.8, f3 - 1.9, f3 + 0.1) }
        sbox("dark", w1 + 2, w1 + 8, -2.5, -2.2, f3 + 0.3, R - 1.3)

        // Nord-ouest, côté paddock : enclos techniques à murs rouges pleine hauteur, panneaux solaires entre eux.
        func enclosure(_ s0: Float, _ s1: Float, _ d0: Float, _ d1: Float, _ y: Float, _ h: Float, rimKey: String = "red") {
            let rim: Float = 0.3
            sbox(rimKey, s0, s1, d0, d0 + rim, y, y + h); sbox(rimKey, s0, s1, d1 - rim, d1, y, y + h)
            sbox(rimKey, s0, s0 + rim, d0, d1, y, y + h); sbox(rimKey, s1 - rim, s1, d0, d1, y, y + h)
            sbox("gravel", s0, s1, d0, d1, y, y + 0.08)
            // Gaines en boucle, centrales de traitement d'air blanches, groupes froids gris de tailles variées.
            let mid = (d0 + d1) / 2, len = s1 - s0
            sbox("duct", s0 + 1.2, s1 - 1.2, mid - 0.7, mid + 0.7, y, y + 0.9)
            sbox("duct", s0 + 1.2, s0 + 2.6, d0 + 0.8, d1 - 0.8, y, y + 0.9)
            sbox("duct", s1 - 2.6, s1 - 1.2, d0 + 0.8, d1 - 0.8, y, y + 0.9)
            sbox("duct", s0 + len * 0.41, s0 + len * 0.41 + 1.2, d0 + 0.8, mid, y, y + 1.1)
            sbox("canopy", s0 + len * 0.18, s0 + len * 0.18 + 6, d0 + 0.8, d0 + 3.6, y, y + 2.2)
            sbox("canopy", s0 + len * 0.63, s0 + len * 0.63 + 4.5, d1 - 4.0, d1 - 0.8, y, y + 1.9)
            var s = s0 + 0.8
            while s < s1 - 1.5 {
                let w = 1.0 + rnd() * 2.6, dep = 1.0 + rnd() * 2.0, hgt = 0.6 + rnd() * 1.4
                let side = rnd() < 0.5, dd = side ? d0 + 0.5 + rnd() * 0.5 : d1 - 0.5 - dep - rnd() * 0.5
                if s + w < s1 - 0.6 { sbox(rnd() < 0.3 ? "mullion" : "deck", s, s + w, dd, dd + dep, y, y + hgt) }
                s += w + 0.3 + rnd() * 1.8
            }
        }
        sbox("canopy", 0, S * 0.14, 8.0, back3, f3, R + 0.3)                       // bout nord-ouest fermé, deux lanterneaux
        sbox("duct", S * 0.03, S * 0.03 + 5, 11, 16, R + 0.3, R + 0.7)
        sbox("duct", S * 0.08, S * 0.08 + 5, 11, 16, R + 0.3, R + 0.7)
        enclosure(S * 0.14, S * 0.36, 8.0, back3, f3, L + 0.3)
        sbox("gravel", S * 0.36, S * 0.44, 8.0, back3, f3, f3 + 0.08)
        var row = S * 0.37 + 0.5                                                      // champ solaire : rangées inclinées
        while row < S * 0.43 - 1 { sbox("solar", row, row + 1.4, 9.0, back3 - 1.0, f3 + 0.3, f3 + 0.8); row += 1.9 }
        enclosure(S * 0.44, S * 0.66, 8.0, back3, f3, L + 0.3)
        sbox("gravel", S * 0.66, glazed, 8.0, back3, f3, f3 + 0.08)
        sbox("canopy", S * 0.36, S * 0.44, back3 - 0.3, back3, f3, R - 1.2)          // garde-corps arrière plein entre enclos
        sbox("canopy", S * 0.66, glazed, back3 - 0.3, back3, f3, R - 1.2)

        // Sud-est : étage vitré sur toute la profondeur, poteaux rouges côté paddock, toit en cadre blanc et machines au centre.
        sbox("wall", glazed, S, -1.8, back3 - 0.3, f3, R)
        sbox("glass", glazed, S - 0.2, back3 - 0.3, back3 - 0.1, f3, R - 1.2)
        var mull = glazed + 1.6
        while mull < S - 1 { sbox("mullion", mull, mull + 0.07, -2.1, -2.0, f3, R - 1.2); mull += 1.55 }
        sbox("canopy", glazed, S, back3 - 0.1, back3 + 0.5, R - 1.2, R + 0.3)
        sbox("canopy", glazed, S, -2.8, 6.0, R, R + 0.3)
        sbox("canopy", glazed, S, back3 - 3.0, back3 + 0.5, R, R + 0.3)
        sbox("canopy", glazed, glazed + 1.5, 6.0, back3 - 3.0, R, R + 0.3)
        sbox("canopy", S - 6, S, 6.0, back3 - 3.0, R, R + 0.3)
        enclosure(glazed + 1.5, S - 6, 6.0, back3 - 3.0, R, 0.5, rimKey: "canopy")
        // Bout sud-est en gradins inversés : chaque niveau déborde plus que celui du dessous, toit blanc en proue.
        for (k, y) in [f1, f2, f3].enumerated() {
            let out: Float = 2.5 + Float(k) * 1.5
            xbox(k == 0 ? "canopy" : "duct", S, S + out, -3.0, back2, y - 0.35, y + 0.25)   // plateau
            xbox("glass", S + out - 0.4, S + out - 0.2, -2.0, back2 - 0.6, y + 0.25, y + L - 0.35)
            xbox("wall", S, S + out - 0.4, -1.8, back2 - 0.6, y + 0.25, y + L - 0.35)
        }
        xbox("canopy", S, S + 7.0, -2.8, back3 + 0.5, R - 0.6, R + 0.3)
        xbox("canopy", S + 6.4, S + 7.0, -2.8, back3 + 0.5, R - 1.6, R - 0.6)

        // Podium : cadre rouge sur trois niveaux jusque sous le bandeau, fond sombre, plateau en saillie sur la voie.
        let t = S * 0.85
        sbox("red", t - 3.6, t - 2.8, -3.4, -1.8, f1 + 0.5, R - 1.2)
        sbox("red", t + 2.8, t + 3.6, -3.4, -1.8, f1 + 0.5, R - 1.2)
        sbox("red", t - 3.6, t + 3.6, -3.4, -1.8, R - 2.2, R - 1.2)
        sbox("dark", t - 2.8, t + 2.8, -2.0, -1.8, f1 + 0.5, R - 2.2)
        sbox("dark", t - 3.4, t + 3.4, -6.6, -3.2, f1, f1 + 0.45)                     // plateau du podium
        sbox("canopy", t - 3.5, t + 3.5, -6.8, -6.5, f1 - 0.3, f1 + 0.6)              // rive blanche
        sbox("canopy", t - 3.5, t - 3.3, -6.6, -3.2, f1 - 0.3, f1 + 0.6)
        sbox("canopy", t + 3.3, t + 3.5, -6.6, -3.2, f1 - 0.3, f1 + 0.6)
        sbox("glass", t - 3.3, t + 3.3, -6.5, -6.4, f1 + 0.6, f1 + 1.6)                // garde-corps vitré
        return m
    }

    /// Équipement d'un arrêt au stand devant un garage : cadre peint, six piles de pneus, deux crics, deux chariots de pistolets,
    /// extincteur, feu de sortie rouge et vert sous la façade.
    /// `centre` et `along` : milieu de la case et sens des voitures (unité) ; `toward` : de la voie vers le garage (unité).
    static func pitBox(centre: V2, along: V2, toward: V2, ground: Float, trim: String, facade: V2, facing: V2, facadeHeight: Float) -> Mesh {
        var m = Mesh()
        let v = V2(-along.y, along.x)
        // Cadre de la case, peint sur la voie.
        let length: Float = 6.2, width: Float = 2.7, thick: Float = 0.12, y = ground
        m.box(trim, centre: centre + along * (length / 2), y: y, u: v, length: width, width: thick, height: 0.02)
        m.box(trim, centre: centre - along * (length / 2), y: y, u: v, length: width, width: thick, height: 0.02)
        m.box(trim, centre: centre + v * (width / 2), y: y, u: along, length: length, width: thick, height: 0.02)
        m.box(trim, centre: centre - v * (width / 2), y: y, u: along, length: length, width: thick, height: 0.02)
        // Piles de pneus côté garage : quatre pneus noirs, un liseré de gomme (tendre, medium, dur).
        let rubber = ["soft", "medium", "hard"]
        for (k, offset) in [-2.4, -1.6, -0.8, 0.8, 1.6, 2.4].enumerated() {
            let c = centre + toward * 2.1 + along * Float(offset)
            for tyre in 0..<4 { m.cylinder("tyre", centre: c, y: y + Float(tyre) * 0.29, radius: 0.33, height: 0.29) }
            m.cylinder(rubber[k % 3], centre: c, y: y + 0.58, radius: 0.335, height: 0.05)
        }
        // Crics devant et derrière la voiture : socle, colonne, tête.
        for end: Float in [-3.15, 3.15] {
            let c = centre + along * end - toward * 0.2
            m.box("jack", centre: c, y: y, u: v, length: 0.9, width: 0.34, height: 0.1)
            m.box("jack", centre: c, y: y + 0.1, u: along, length: 0.12, width: 0.12, height: 0.75)
            m.box("metal", centre: c, y: y + 0.85, u: v, length: 0.5, width: 0.14, height: 0.1)
            m.box("metal", centre: c + toward * 0.08, y: y + 0.6, u: along, length: 0.05, width: 0.05, height: 0.9)
        }
        // Chariots de pistolets à écrous, sur le flanc de la case.
        for end: Float in [-4.0, 4.0] {
            let c = centre + along * end + toward * 1.2
            m.box("cart", centre: c, y: y + 0.12, u: along, length: 0.9, width: 0.55, height: 0.7)
            m.box("jack", centre: c, y: y + 0.82, u: along, length: 0.9, width: 0.55, height: 0.04)
            for wheel: Float in [-1, 1] { m.cylinder("tyre", centre: c + along * (wheel * 0.3) + v * 0.2, y: y, radius: 0.1, height: 0.12, sides: 8) }
        }
        // Extincteur contre la façade.
        let e = centre + toward * 3.0 + along * 3.4
        m.cylinder("extinguisher", centre: e, y: y, radius: 0.09, height: 0.55, sides: 8)
        // Feu de sortie au-dessus de la case : rouge au-dessus, vert dessous, face à la voie.
        let lampCentre = V2(facade.x, facade.y)
        m.box("dark", centre: lampCentre + facing * 0.15, y: facadeHeight, u: V2(-facing.y, facing.x), length: 0.7, width: 0.3, height: 0.85)
        m.disc("signalRed", centre: SIMD3(lampCentre.x + facing.x * 0.31, facadeHeight + 0.6, lampCentre.y + facing.y * 0.31), facing: facing, radius: 0.14)
        m.disc("signalGreen", centre: SIMD3(lampCentre.x + facing.x * 0.31, facadeHeight + 0.25, lampCentre.y + facing.y * 0.31), facing: facing, radius: 0.14)
        return m
    }
}
