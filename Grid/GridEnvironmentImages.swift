import ModelIO
import RealityKit
import SwiftUI
import simd

// MARK: - Background
@MainActor
func makeBackgroundDome()
  -> ModelEntity
{
  var material =
    UnlitMaterial(
      color:
        UIColor(
          hue: 0.0,
          saturation: 0.0,
          brightness: 0.02,
          alpha: 1.0
        )
    )
  material.faceCulling =
    .none
  return ModelEntity(
    mesh:
      .generateSphere(
        radius: 5000
      ),
    materials: [material]
  )
}
// MARK: - Ambient Environment
@MainActor
func makeAmbientEnvironment()
  async
  -> EnvironmentResource?
{
  guard
    let image =
      makeStudioEquirectangularImage()
  else {
    appLog(
      "❌ Could not generate the ambient environment image"
    )
    return nil
  }
  do {
    return try await EnvironmentResource(
      equirectangular:
        image,
      withName:
        "StudioEnvironment"
    )
  } catch {
    appLog(
      "❌ Ambient environment error : \(error)"
    )
    return nil
  }
}
// Image équirectangulaire 2:1
func makeStudioEquirectangularImage()
  -> CGImage?
{
  let width =
    1024
  let height =
    512
  guard
    let context =
      CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space:
          CGColorSpaceCreateDeviceRGB(),
        bitmapInfo:
          CGImageAlphaInfo
          .premultipliedLast
          .rawValue
      )
  else {
    return nil
  }
  // -------------------------------------------------
  // Fond
  // -------------------------------------------------
  let colors =
    [
      CGColor(
        gray: 0.12,
        alpha: 1.0
      ),
      CGColor(
        gray: 0.03,
        alpha: 1.0
      ),
      CGColor(
        gray: 0.01,
        alpha: 1.0
      ),
    ] as CFArray
  if let gradient =
    CGGradient(
      colorsSpace:
        CGColorSpaceCreateDeviceGray(),
      colors:
        colors,
      locations: [0.0, 0.5, 1.0]
    )
  {
    context.drawLinearGradient(
      gradient,
      start:
        CGPoint(
          x: 0,
          y:
            CGFloat(
              height
            )
        ),
      end:
        CGPoint(
          x: 0,
          y: 0
        ),
      options: []
    )
  }
  // -------------------------------------------------
  // Softboxes
  // -------------------------------------------------
  func softbox(
    x: CGFloat,
    y: CGFloat,
    width w: CGFloat,
    height h: CGFloat,
    brightness: CGFloat
  ) {
    let layers =
      10
    let feather: CGFloat = 26
    for i in 0..<layers {
      let t =
        CGFloat(i)
        / CGFloat(
          layers - 1
        )
      let grow =
        (1 - t)
        * feather
      let rect =
        CGRect(
          x:
            x - grow,
          y:
            y - grow,
          width:
            w + 2 * grow,
          height:
            h + 2 * grow
        )
      let radius =
        min(
          rect.width,
          rect.height
        )
        * 0.25
      context.setFillColor(
        gray:
          1.0,
        alpha:
          brightness * 0.22
      )
      context.addPath(
        CGPath(
          roundedRect:
            rect,
          cornerWidth:
            radius,
          cornerHeight:
            radius,
          transform:
            nil
        )
      )
      context.fillPath()
    }
  }
  softbox(
    x: 256,
    y: 400,
    width: 512,
    height: 90,
    brightness: 1.0
  )
  softbox(
    x: 120,
    y: 230,
    width: 36,
    height: 200,
    brightness: 0.8
  )
  softbox(
    x: 868,
    y: 230,
    width: 36,
    height: 200,
    brightness: 0.8
  )
  softbox(
    x: 490,
    y: 290,
    width: 44,
    height: 120,
    brightness: 0.6
  )
  return context.makeImage()
}

enum GridLayoutSettings {

  // Nombre de places toujours créées, quelle que soit la course :
  // garde la même géométrie (route, chemin caméra) d'un circuit à
  // l'autre, pour ne jamais reconstruire la scène en changeant de course.
  static let maxCars: Int = 24

  // Durée du fondu des voitures lors d'un changement de course.
  static let carFadeDuration: TimeInterval = 0.45
}

// MARK: - Ground Fade
enum RoadFadeSettings {
  static let horizontalPlateau: Float = 0.55
  static let verticalPlateau: Float = 0.55
}
func makeGroundFadeImage(
  width: Int = 512,
  height: Int = 128
) -> CGImage? {
  var pixels =
    [UInt8](
      repeating:
        0,
      count:
        width * height
    )
  for y in 0..<height {
    let v =
      Float(y)
      / Float(
        height - 1
      )
      * 2
      - 1
    let alphaV =
      1
      - smoothstep(
        RoadFadeSettings
          .verticalPlateau,
        1.0,
        abs(v)
      )
    for x in 0..<width {
      let u =
        Float(x)
        / Float(
          width - 1
        )
        * 2
        - 1
      let alphaU =
        1
        - smoothstep(
          RoadFadeSettings
            .horizontalPlateau,
          1.0,
          abs(u)
        )
      pixels[
        y * width + x
      ] =
        UInt8(
          (alphaU
            * alphaV
            * 255)
            .rounded()
        )
    }
  }
  guard
    let context =
      CGContext(
        data:
          &pixels,
        width:
          width,
        height:
          height,
        bitsPerComponent:
          8,
        bytesPerRow:
          width,
        space:
          CGColorSpaceCreateDeviceGray(),
        bitmapInfo:
          CGImageAlphaInfo
          .none
          .rawValue
      )
  else {
    return nil
  }
  return context.makeImage()
}
func smoothstep(
  _ edge0: Float,
  _ edge1: Float,
  _ x: Float
) -> Float {
  let t =
    max(
      0,
      min(
        1,
        (x - edge0)
          / (edge1 - edge0)
      )
    )
  return
    t
    * t
    * (3
      - 2 * t)
}
