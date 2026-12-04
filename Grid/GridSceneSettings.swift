import ModelIO
import RealityKit
import SwiftUI
import simd

// MARK: - Depth of Field
enum DepthOfFieldSettings {
  static let isEnabled =
    true
  static let transition: Float =
    2.5
  static let maxBlur: Float =
    0.012
}
// MARK: - Focus Zone
enum FocusZone {
  static let distance: Float =
    1.6
  static let depth: Float =
    2.2
  static let softness: Float =
    1.7
}
// MARK: - TopDown Settings
enum TopDownSettings {
  static let heightMultiplier: Float =
    6.0
  static let transitionDuration: TimeInterval =
    2.0

  // Bornes de sécurité pour la durée de rotation héritée
  // de la vitesse du travelling.
  static let minTransitionDuration: TimeInterval =
    0.8

  static let maxTransitionDuration: TimeInterval =
    2.0

  static let pointsPerRow: CGFloat =
    160
  static let snapDuration: TimeInterval =
    0.3
  static let spotlightStaggerSeconds: Double =
    0.25
  static let spotIlluminance: Float =
    10000
  static let spotlightFadeDistance: Float =
    0.50
  static let spotlightFullDistance: Float =
    0.35
}
// MARK: - TopDown Row
// Position d'une voiture sur la grille.
// Sert notamment à déterminer quelle voiture est la plus proche
// de la caméra pendant le travelling lorsqu'on appuie sur l'écran.
struct GridCarPosition {
  let position: Int
  let x: Float
}
// Une "ligne" de la grille (2 voitures), pour la navigation en plongée
struct TopDownRow {
  let centerX: Float
  let spotlights: [Entity]
  let positions: [Int]
}
// MARK: - Lighting Settings
enum LightingSettings {
  static let keyIlluminance: Float =
    9000
  static let spillIlluminance: Float =
    2500
  static let ambientIntensity: Float =
    60
  static let environmentExponent: Float =
    0.5
}
