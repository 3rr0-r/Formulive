import ModelIO
import RealityKit
import SwiftUI
import simd

// MARK: - Entity Hierarchy
extension Entity {
  func forEachInHierarchy(
    _ body:
      (Entity) -> Void
  ) {
    body(
      self
    )
    for child
      in children
    {
      child.forEachInHierarchy(
        body
      )
    }
  }
}
// MARK: - UIColor Hex
extension UIColor {
  convenience init(
    hex:
      String
  ) {
    var hexSanitized =
      hex.trimmingCharacters(
        in:
          .whitespacesAndNewlines
      )
    hexSanitized =
      hexSanitized
      .replacingOccurrences(
        of:
          "#",
        with:
          ""
      )
    var rgb: UInt64 =
      0
    Scanner(
      string:
        hexSanitized
    )
    .scanHexInt64(
      &rgb
    )
    let red =
      CGFloat(
        (rgb >> 16)
          & 0xFF
      )
      / 255.0
    let green =
      CGFloat(
        (rgb >> 8)
          & 0xFF
      )
      / 255.0
    let blue =
      CGFloat(
        rgb
          & 0xFF
      )
      / 255.0
    self.init(
      red:
        red,
      green:
        green,
      blue:
        blue,
      alpha:
        1.0
    )
  }
}
