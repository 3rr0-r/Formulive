//
//  PredictionsModels.swift
//  Formulive
//
//  Jeu « Predictions » : modèles et barème. Les données viennent du serveur (PredictionsStore).
//

import SwiftUI

/// Questions d'un Grand Prix. Un seul mode : le minimum requis (`minPlaces`) suffit, chaque place de plus rapporte les mêmes points.
nonisolated enum PQ: String, Codable, CaseIterable, Identifiable, Sendable {
    case grid, finish, fastestLap, driverOfDay, firstRetirement, safetyCar, sprintGrid, sprintFinish
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .grid: "Starting grid"
        case .finish: "Race finish"
        case .fastestLap: "Fastest lap"
        case .driverOfDay: "Driver of the day"
        case .firstRetirement: "First retirement"
        case .safetyCar: "Safety car"
        case .sprintGrid: "Sprint grid"
        case .sprintFinish: "Sprint finish"
        }
    }
    var symbol: String {
        switch self {
        case .grid: "flag.checkered"
        case .finish: "trophy.fill"
        case .fastestLap: "timer"
        case .driverOfDay: "star.fill"
        case .firstRetirement: "xmark.octagon.fill"
        case .safetyCar: "car.fill"
        case .sprintGrid: "bolt.fill"
        case .sprintFinish: "bolt.circle.fill"
        }
    }
    var isSprint: Bool { self == .sprintGrid || self == .sprintFinish }
    var isYesNo: Bool { self == .safetyCar }
    /// Classement ordonné (P1, P2, P3…) plutôt qu'un seul choix.
    var isOrdered: Bool { self == .grid || self == .finish || isSprint }
    var minPlaces: Int { isOrdered ? (isSprint ? 3 : 5) : (isYesNo ? 0 : 1) }
    var maxPlaces: Int { isOrdered ? 22 : (isYesNo ? 0 : 1) }
    /// Seule l'arrivée de la course accueille le pilote « risqué » (×2).
    var hasRisky: Bool { self == .finish }

    /// Points d'une place exacte (index 0 = P1) ; 0 au-delà de la profondeur notée.
    func placePoints(_ i: Int) -> Int {
        guard i < depth else { return 0 }
        switch self {
        case .grid: return i == 0 ? 15 : 2
        case .finish: return i == 0 ? 20 : (i < 3 ? 8 : 2)
        case .sprintGrid: return i == 0 ? 6 : 1
        case .sprintFinish: return i == 0 ? 10 : (i < 3 ? 4 : 1)
        case .fastestLap: return 5
        case .driverOfDay: return 3
        case .firstRetirement: return 5
        case .safetyCar: return 4
        }
    }
    var depth: Int { isOrdered ? (isSprint ? 8 : 10) : 1 }
    var maxPoints: Int { (0..<depth).reduce(0) { $0 + placePoints($1) } }

    static func list(sprint: Bool) -> [PQ] { allCases.filter { sprint || !$0.isSprint } }
    static func maxPoints(sprint: Bool) -> Int { list(sprint: sprint).reduce(0) { $0 + $1.maxPoints } }
}

/// Questions de la saison. Le mode avancé (top 3 à 5) n'existe que pour les titres.
nonisolated enum PSeasonQ: String, Codable, CaseIterable, Identifiable, Sendable {
    case champDriver, champTeam, mostWins, mostPoles, mostRetirements, mostPenalties
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .champDriver: "Drivers' champion"
        case .champTeam: "Constructors' champion"
        case .mostWins: "Most wins"
        case .mostPoles: "Most pole positions"
        case .mostRetirements: "Most retirements"
        case .mostPenalties: "Most penalties"
        }
    }
    var symbol: String {
        switch self {
        case .champDriver: "person.fill"
        case .champTeam: "building.2.fill"
        case .mostWins: "trophy.fill"
        case .mostPoles: "flag.checkered"
        case .mostRetirements: "xmark.octagon.fill"
        case .mostPenalties: "exclamationmark.triangle.fill"
        }
    }
    var isTeam: Bool { self == .champTeam }
    var isWorst: Bool { self == .mostRetirements || self == .mostPenalties }
    var supportsAdvanced: Bool { self == .champDriver || self == .champTeam }
    var base: Int { self == .champDriver ? 30 : (self == .champTeam ? 25 : 10) }
    /// Points des places 2 et 3 en mode avancé.
    var slotPoints: Int { self == .champDriver ? 12 : 10 }
}

nonisolated struct PDriver: Identifiable, Hashable, Sendable {
    let id: String, code: String, name: String, team: String
}
nonisolated struct PTeam: Identifiable, Hashable, Sendable {
    let id: String, name: String, hex: String
}
nonisolated struct PWeekend: Sendable {
    let round: Int, name: String, flag: String, sprint: Bool
    init(_ w: GameWeekend) {
        round = w.round; name = w.name; sprint = w.sprint
        // `country_code` (ISO à deux lettres) → drapeau ; sinon rien (aucun drapeau inventé).
        let code = (w.countryCode ?? "").uppercased()
        flag = code.count == 2 && code.allSatisfy(\.isASCII)
            ? String(code.unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }.map(Character.init)) : ""
    }
}

nonisolated enum PVisor: String, Codable, CaseIterable, Sendable {
    case grey, dark, iridium, gold, redMirror, blueMirror
    var title: LocalizedStringKey {
        switch self {
        case .grey: "Grey"
        case .dark: "Dark"
        case .iridium: "Iridium"
        case .gold: "Gold"
        case .redMirror: "Red mirror"
        case .blueMirror: "Blue mirror"
        }
    }
    /// Rampe (bord, sombre, base, clair, reflet) ; nil = visière d'origine.
    var ramp: [String]? {
        switch self {
        case .grey: nil
        case .dark: ["0B0B0F", "15151C", "1F1F29", "34343F", "5A5A68"]
        case .iridium: ["2B2F6B", "4A58B8", "7C6CF0", "58D0E8", "E0F6FF"]
        case .gold: ["5A3E0A", "9C6B12", "D9A21C", "F3CF5A", "FFF3BE"]
        case .redMirror: ["4A0C14", "8E1426", "D6283C", "F0707E", "FFD2D6"]
        case .blueMirror: ["0C2A4A", "14508E", "2884D6", "70BCF0", "D2ECFF"]
        }
    }
}

/// Motif posé sur la coque, dessiné avec la couleur secondaire.
nonisolated enum PSticker: String, Codable, CaseIterable, Sendable {
    case none, band, check, dots, bolt, star
    var title: LocalizedStringKey {
        switch self {
        case .none: "None"
        case .band: "Band"
        case .check: "Checker"
        case .dots: "Dots"
        case .bolt: "Bolt"
        case .star: "Star"
        }
    }
    private static let starBits = ["...#...", "..###..", "#######", ".#####.", "..###..", ".##.##."]
    private static let boltBits = ["...#.", "..##.", ".##..", "####.", "..##.", ".##..", ".#..."]
    private static func bit(_ m: [String], _ cx: Int, _ cy: Int, _ ox: Int, _ oy: Int) -> Bool {
        let r = cy - oy, c = cx - ox
        return m.indices.contains(r) && m[r].count > c && c >= 0 && Array(m[r])[c] == "#"
    }
    /// Le pixel (x, y) de l'image 72×70 du casque porte-t-il le motif ? (grille d'origine : pixels doublés)
    func covers(_ x: Int, _ y: Int) -> Bool {
        let cx = x / 2, cy = y / 2
        switch self {
        case .none: return false
        case .band: return ((cx - 2 * cy) % 14 + 14) % 14 < 3
        case .check: return cy >= 17 && (cx / 2 + cy / 2) % 2 == 0
        case .dots: return cx % 5 == 2 && cy % 5 == 2
        case .bolt: return Self.bit(Self.boltBits, cx, cy, 6, 21)
        case .star: return Self.bit(Self.starBits, cx, cy, 6, 20)
        }
    }
}

nonisolated struct PHelmet: Codable, Hashable, Sendable {
    var shell = "E8002D"
    var accent = "FFFFFF"
    var visor: PVisor = .grey
    var sticker: PSticker = .none
}

nonisolated struct PMember: Codable, Identifiable, Hashable, Sendable {
    var id: String, name: String, helmet: PHelmet
    var gp: Double, season: Double
}

nonisolated struct PGroup: Codable, Identifiable, Hashable, Sendable {
    var id: String, name: String, code: String, ownerID: String
    var members: [PMember], pending: [PMember] = [], banned: [PMember] = []
    var approveJoins = false
    var gpQuestions: [String], seasonQuestions: [String]
    var maxMembers = 5
}

nonisolated struct PHistory: Codable, Hashable, Sendable {
    var round: Int, score: Int, max: Int
    var answers: [String: [String]]
    /// Tout juste : +50 % des points (décidé et calculé par le serveur).
    var perfect = false
}

nonisolated struct PResult: Hashable, Sendable {
    /// Réponses officielles par question.
    var answers: [String: [String]]
    var earned: [String: Int]
    var total: Double, max: Double
    var perfect = false
    var totalText: String { total.formatted(.number.precision(.fractionLength(0...1))) }
}

/// Événement spécial affiché par une animation autour du nom dans les classements (fourni par le serveur).
nonisolated enum PRowEvent: Hashable, Sendable { case perfect, streak }

nonisolated struct PRankRow: Identifiable, Sendable {
    var id: String, name: String, helmet: PHelmet, gp: Double, season: Double, isMe: Bool
    var events: Set<PRowEvent> = []
    /// Rang officiel du serveur ; nil : aucun week-end noté.
    var rank: Int?
    var isFriend = false, isFavourite = false
    var score: Double { gp * 50 + season * 50 }
}

// MARK: - Référentiel (pilotes, écuries)

nonisolated enum PRoster {
    static let teams: [PTeam] = [
        .init(id: "mcl", name: "McLaren", hex: "FF8000"), .init(id: "mer", name: "Mercedes", hex: "27F4D2"),
        .init(id: "fer", name: "Ferrari", hex: "E8002D"), .init(id: "rbr", name: "Red Bull", hex: "3671C6"),
        .init(id: "wil", name: "Williams", hex: "64C4FF"), .init(id: "ast", name: "Aston Martin", hex: "229971"),
        .init(id: "rb", name: "Racing Bulls", hex: "6692FF"), .init(id: "haas", name: "Haas", hex: "B6BABD"),
        .init(id: "aud", name: "Audi", hex: "9AA0A6"), .init(id: "alp", name: "Alpine", hex: "0093CC"),
        .init(id: "cad", name: "Cadillac", hex: "C9A227"),
    ]
    /// Pilotes de la saison (mêmes slugs que `GET /v1/game/roster`, vérifié par GameLiveTests).
    static let drivers: [PDriver] = [
        .init(id: "nor", code: "NOR", name: "Lando Norris", team: "mcl"),
        .init(id: "pia", code: "PIA", name: "Oscar Piastri", team: "mcl"),
        .init(id: "ver", code: "VER", name: "Max Verstappen", team: "rbr"),
        .init(id: "rus", code: "RUS", name: "George Russell", team: "mer"),
        .init(id: "lec", code: "LEC", name: "Charles Leclerc", team: "fer"),
        .init(id: "ham", code: "HAM", name: "Lewis Hamilton", team: "fer"),
        .init(id: "ant", code: "ANT", name: "Kimi Antonelli", team: "mer"),
        .init(id: "alo", code: "ALO", name: "Fernando Alonso", team: "ast"),
        .init(id: "alb", code: "ALB", name: "Alexander Albon", team: "wil"),
        .init(id: "sai", code: "SAI", name: "Carlos Sainz", team: "wil"),
        .init(id: "gas", code: "GAS", name: "Pierre Gasly", team: "alp"),
        .init(id: "had", code: "HAD", name: "Isack Hadjar", team: "rbr"),
        .init(id: "hul", code: "HUL", name: "Nico Hülkenberg", team: "aud"),
        .init(id: "bea", code: "BEA", name: "Oliver Bearman", team: "haas"),
        .init(id: "law", code: "LAW", name: "Liam Lawson", team: "rb"),
        .init(id: "bor", code: "BOR", name: "Gabriel Bortoleto", team: "aud"),
        .init(id: "oco", code: "OCO", name: "Esteban Ocon", team: "haas"),
        .init(id: "col", code: "COL", name: "Franco Colapinto", team: "alp"),
        .init(id: "str", code: "STR", name: "Lance Stroll", team: "ast"),
        .init(id: "lin", code: "LIN", name: "Arvid Lindblad", team: "rb"),
        .init(id: "per", code: "PER", name: "Sergio Pérez", team: "cad"),
        .init(id: "bot", code: "BOT", name: "Valtteri Bottas", team: "cad"),
    ]
    static let totalRounds = 24

    static func driver(_ id: String) -> PDriver? { drivers.first { $0.id == id } }
    static func team(_ id: String) -> PTeam? { teams.first { $0.id == id } }
    static func teamHex(forDriver id: String) -> String { team(driver(id)?.team ?? "")?.hex ?? "888888" }
    /// Hash stable (hashValue change à chaque lancement).
    static func hash(_ s: String) -> UInt64 {
        var h = s.utf8.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1) }
        h = (h ^ (h >> 30)) &* 0xbf58476d1ce4e5b9   // mélange final : les graines voisines se dispersent
        h = (h ^ (h >> 27)) &* 0x94d049bb133111eb
        return h ^ (h >> 31)
    }
}

/// Couleurs proposées pour la coque et le motif : neutres, couleurs d'écuries, puis quelques autres.
nonisolated enum PHelmetPalette {
    static let all: [String] = ["FFFFFF", "C8CCD0", "6B7078", "111111"]
        + PRoster.teams.map(\.hex)
        + ["D6283C", "FF5FA2", "B03FD0", "6A3FD0", "1F2A8F", "22C7C7", "7ED321", "F2E23A", "FFB000", "8B5A2B", "E8D8B0", "556B2F"]
}

extension Color {
    /// Couleur depuis « RRGGBB ».
    init(pxHex hex: String) {
        let v = UInt32(hex, radix: 16) ?? 0x888888
        self.init(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
    }
}
