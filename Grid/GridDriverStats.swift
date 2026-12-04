import ModelIO
import RealityKit
import SwiftUI
import simd

struct DriverStatsCard: View {

    let card: DriverCard
    let contentOpacity: Double

    var body: some View {

        VStack(alignment: .leading, spacing: 14) {

            HStack(spacing: 12) {

                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(card.teamColor))
                    .frame(width: 4, height: 44)

                VStack(alignment: .leading, spacing: 2) {

                    Text(card.name)
                        .font(.headline)

                    Text(card.team)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text("#\(card.driverNumber)")
                    .font(
                        .system(
                            size: 30,
                            weight: .bold,
                            design: .rounded
                        )
                    )
                    .foregroundStyle(
                        Color(card.teamColor)
                    )
            }

            HStack {

                stat(
                    "Position",
                    "P\(card.position)"
                )

                Spacer()

                stat(
                    "Qualification time",
                    card.lapTime
                )

                Spacer()

                stat(
                    "Pole interval",
                    card.gap
                )
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: 420)
        .opacity(contentOpacity)
        .modifier(GlassBackground())
    }

    private func stat(
        _ title: String,
        _ value: String
    ) -> some View {

        VStack(alignment: .leading, spacing: 2) {

            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(value)
                .font(
                    .system(
                        .body,
                        design: .rounded,
                        weight: .semibold
                    )
                )
                .monospacedDigit()
        }
    }
}
// MARK: - Scene Result
@MainActor
struct GridScene {

  let root: Entity
  var camera: Entity? = nil
  var cameraEnd: Transform? = nil
  var lightRig: Entity? = nil
  var lightRigEnd: Transform? = nil
  var cameraDuration: TimeInterval = 15.0
  var cameraStartX: Float = 0
  var cameraTravelSpeed: Float = 0
  var cameraEndX: Float = 0
  // TopDown
  var topDownRows: [TopDownRow] = []
  var topDownHeight: Float = 0
  // Positions des voitures
  // utilisées pour détecter la voiture
  // la plus proche lors d'un tap.
  var gridCarPositions: [GridCarPosition] = []
    var carsByPosition: [Int: Entity] = [:]
    
    var carLength: Float = 1
    var carWidth: Float = 0.4
    var finishLine: Entity? = nil
    
  func startCameraAnimation()
    -> (camera: AnimationPlaybackController, lightRig: AnimationPlaybackController?)?
  {
    guard let camera,
      let cameraEnd
    else {
      return nil
    }

    let cameraController =
      camera.move(
        to:
          cameraEnd,
        relativeTo:
          root,
        duration:
          cameraDuration,
        timingFunction:
          .easeInOut
      )

    var lightController:
      AnimationPlaybackController? = nil

    if let lightRig,
      let lightRigEnd
    {
      lightController =
        lightRig.move(
          to:
            lightRigEnd,
          relativeTo:
            root,
          duration:
            cameraDuration,
          timingFunction:
            .easeInOut
        )
    }

    return (
      camera: cameraController,
      lightRig: lightController
    )
  }
}
// MARK: - Model Loading
@MainActor
func loadModelEntity()
  async
  -> Entity?
{
  do {
    // -------------------------------------------------
    // 1. USDZ
    // -------------------------------------------------
    if let usdzURL =
      Bundle.main.url(
        forResource:
          "F1Model",
        withExtension:
          "usdz"
      )
    {
      return try await Entity(
        contentsOf:
          usdzURL
      )
    }
    // -------------------------------------------------
    // 2. OBJ → USD
    // -------------------------------------------------
    guard
      let objURL =
        Bundle.main.url(
          forResource:
            "F1Model",
          withExtension:
            "obj"
        )
    else {
      return nil
    }
    let usdURL =
      try await convertOBJToUSD(
        objURL
      )
    return try await Entity(
      contentsOf:
        usdURL
    )
  } catch {
    appLog(
      "❌ Model conversion/loading error : \(error)"
    )
    return nil
  }
}
