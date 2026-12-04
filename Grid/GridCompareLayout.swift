import ModelIO
import RealityKit
import SwiftUI
import simd

// MARK: - Compare Settings
enum CompareSettings {
  // Longueur réelle d'une F1 (m) : sert à convertir des mètres réels
  // en unités du modèle 3D (échelle = longueur du modèle / 5,5 m).
  static let realCarLengthMeters: Float = 5.5

  // Direction "avant" des voitures sur l'axe X (P1 est à X le plus petit,
  // la caméra avance vers -X) → l'avant pointe vers -X.
  static let frontDirection: Float = -1

  // Écart entre deux couloirs latéraux, en largeurs de voiture.
  static let laneSpacingFactor: Float = 1.3
  // Marge minimale pare-choc à pare-choc (1.08 = 8 % de longueur de voiture).
  static let bumperMarginFactor: Float = 1.08

  static let transitionDuration: TimeInterval = 1.0
  static let glideDuration: TimeInterval = 0.6

  // Longueur de sol supplémentaire (en longueurs de voiture) pour que
  // les dernières voitures ne sortent pas du sol en mode comparaison.
  static let extraGroundLengths: Float = 60

  static let fallbackCircuitLengthKm: Double = 5.0
}

// MARK: - Circuit lengths (JSON)
typealias CircuitInfo = AppCircuitInfo

enum CircuitLookup {

  static func load() -> [CircuitInfo] {
    guard
      let url = AppResourceFiles.available("circuitsData.json"),
      let data = try? Data(contentsOf: url),
      let infos = try? JSONDecoder().decode([CircuitInfo].self, from: data)
    else {
      appLog("❌ circuits.json introuvable ou invalide")
      return []
    }
    return infos
  }

  nonisolated private static func normalize(_ string: String) -> String {
    string
      .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
      .lowercased()
      .filter { $0.isLetter || $0.isNumber }
  }

  // Le serveur et le JSON n'utilisent pas toujours le même code pays.
  private static let aliases = ["NED": "NLD", "MYS": "MAL", "MCO": "MON", "ARE": "UAE"]

  private static func canonical(_ code: String) -> String {
    let upper = code.uppercased()
    return aliases[upper] ?? upper
  }

  // Retrouve la longueur (km) du circuit à partir du nom du serveur
  // (circuit_short_name) et du code pays.
  static func lengthKm(
    circuitName: String,
    countryCode: String,
    in infos: [CircuitInfo]
  ) -> Double? {

    let target = normalize(circuitName)
    guard !target.isEmpty else { return nil }

    let byName = infos.filter { info in
      [info.name, info.shortName, info.city]
        .map(normalize)
        .contains { candidate in
          !candidate.isEmpty
            && (candidate.contains(target) || target.contains(candidate))
        }
    }

    if let hit =
      byName.first(where: { canonical($0.countryCode) == canonical(countryCode) })
      ?? byName.first
    {
      return hit.length
    }

    let sameCountry = infos.filter {
      canonical($0.countryCode) == canonical(countryCode)
    }
    return sameCountry.count == 1 ? sameCountry[0].length : nil
  }
}

// MARK: - Compare Layout
struct CompareSlot {
  let position: Int
  let x: Float
  let z: Float
}

func elapsedSeconds(since start: ContinuousClock.Instant) -> Double {
  let c = start.duration(to: .now).components
  return Double(c.seconds) + Double(c.attoseconds) / 1_000_000_000_000_000_000.0
}

// Calcule la position de chaque voiture pour la comparaison des temps.
//
// - Référence = meilleur temps (= P1 en pratique).
// - écart % = temps / référence - 1
// - distance derrière P1 = écart % × longueur du circuit
//   (101 % du temps → 1 % de la longueur du circuit derrière).
// - Les voitures qui se chevauchent sont décalées latéralement
//   dans des couloirs 0, +1, -1, +2, -2…
func computeCompareLayout(
  grid: [StartingGrid],
  circuitLengthKm: Double,
  carLength: Float,
  carWidth: Float,
  poleX: Float
) -> [CompareSlot] {

  let timed: [Double] = grid.compactMap { $0.lapDuration }.filter { $0 > 0 }
  guard let reference = timed.min() else { return [] }

  let metersToUnits = carLength / CompareSettings.realCarLengthMeters
  let circuitMeters = circuitLengthKm * 1000.0
  let minSeparation = carLength * CompareSettings.bumperMarginFactor

  // 1. Distance derrière la pole (en unités 3D)
  var gaps: [(position: Int, gap: Float)] = []
  var untimed: [Int] = []

  for entry in grid {
    if let time = entry.lapDuration, time > 0 {
      let ratio = time / reference - 1.0
      gaps.append((entry.position, Float(ratio * circuitMeters) * metersToUnits))
    } else {
      untimed.append(entry.position)
    }
  }

  // Pilotes sans temps : placés derrière le dernier chronométré.
  var last = gaps.map(\.gap).max() ?? 0
  for position in untimed.sorted() {
    last += minSeparation * 1.5
    gaps.append((position, last))
  }

  gaps.sort { $0.gap < $1.gap }

  // 2. Couloirs latéraux anti-collision
  let laneOrder = [0, 1, -1, 2, -2, 3, -3, 4, -4, 5, -5, 6, -6]
  let laneSpacing = carWidth * CompareSettings.laneSpacingFactor
  var lastGapInLane: [Int: Float] = [:]
  var slots: [CompareSlot] = []

  for item in gaps {

    let lane =
      laneOrder.first { lane in
        guard let previous = lastGapInLane[lane] else { return true }
        return item.gap - previous >= minSeparation
      } ?? 0

    lastGapInLane[lane] = item.gap

    slots.append(
      CompareSlot(
        position: item.position,
        // "derrière" = à l'opposé de l'avant de la voiture
        x: poleX - CompareSettings.frontDirection * item.gap,
        z: Float(lane) * laneSpacing
      )
    )
  }

  return slots
}

// MARK: - Driver stats card

struct DriverCard: Equatable {
  let position: Int
  let driverNumber: Int
  let name: String
  let team: String
  let teamColor: UIColor
  let lapTime: String
  let gap: String
}

// Liquid Glass sur iOS 26+, matériau translucide en repli.
struct GlassBackground: ViewModifier {
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
    if #available(iOS 26.0, *) {
      content.glassEffect(.regular, in: shape)
    } else {
      content.background(.ultraThinMaterial, in: shape)
    }
  }
}
