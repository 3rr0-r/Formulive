import ModelIO
import RealityKit
import SwiftUI
import simd

// Conversion OBJ → USD
func convertOBJToUSD(
  _ objURL: URL
) async throws -> URL {
  try await Task.detached(
    priority:
      .userInitiated
  ) {
    let fileManager =
      FileManager.default
    let build =
      Bundle.main.object(
        forInfoDictionaryKey:
          "CFBundleVersion"
      ) as? String
      ?? "0"
    let cacheDirectory =
      fileManager.urls(
        for:
          .cachesDirectory,
        in:
          .userDomainMask
      )[0]
    let cachedURL =
      cacheDirectory
      .appendingPathComponent(
        "F1Model-\(build).usdc"
      )
    if fileManager.fileExists(
      atPath:
        cachedURL.path
    ) {
      return cachedURL
    }
    guard
      MDLAsset
        .canExportFileExtension(
          "usdc"
        )
    else {
      appLog(
        "❌ ModelIO cannot export USD on this platform"
      )
      throw CocoaError(
        .fileWriteUnknown
      )
    }
    let temporaryURL =
      cacheDirectory
      .appendingPathComponent(
        "F1Model-tmp.usdc"
      )
    try? fileManager.removeItem(
      at:
        temporaryURL
    )
    let asset =
      MDLAsset(
        url:
          objURL
      )
    try asset.export(
      to:
        temporaryURL
    )
    try fileManager.moveItem(
      at:
        temporaryURL,
      to:
        cachedURL
    )
    return cachedURL
  }.value
}
// MARK: - Scene Creation
@MainActor
func makeScene(
  grid: [StartingGrid],
  drivers: [Driver],
  model: Entity?,
  environment:
    EnvironmentResource?
) -> GridScene {
  let root =
    Entity()
  // =====================================================
  // 3D MODEL
  // =====================================================
  guard
    let modelEntity =
      model
  else {
    appLog(
      "❌ Could not load F1Model.obj"
    )
    return GridScene(
      root:
        root
    )
  }
  // =====================================================
  // CREATE TEMPLATE
  // =====================================================
  let template =
    Entity()
  for child
    in Array(
      modelEntity.children
    )
  {
    template.addChild(
      child
    )
  }
  // =====================================================
  // MEASURE MODEL
  // =====================================================
  let bounds =
    template.visualBounds(
      relativeTo:
        template
    )
  let minB =
    bounds.min
  let maxB =
    bounds.max
  // X = longueur
  // Y = hauteur
  // Z = largeur
  let width =
    maxB.z - minB.z
  let height =
    maxB.y - minB.y
  let length =
    maxB.x - minB.x
  let center =
    SIMD3<Float>(
      (minB.x
        + maxB.x) / 2,
      (minB.y
        + maxB.y) / 2,
      (minB.z
        + maxB.z) / 2
    )
  appLog(
    " Dimensions du modèle :"
  )
  appLog(
    "Longueur X = \(length)"
  )
  appLog(
    "Hauteur Y = \(height)"
  )
  appLog(
    "Largeur Z = \(width)"
  )
  // =====================================================
  // SORT GRID
  // =====================================================
  let sortedGrid =
    grid.sorted {
      $0.position
        < $1.position
    }

  // =====================================================
  // CAMERA X EXTENT
  // =====================================================
    let numberOfCars = sortedGrid.count
    appLog("️ Nombre de voitures sur la grille : \(numberOfCars)")

    let slotCount = GridLayoutSettings.maxCars

    let startX = (Float(slotCount) + 1.5) * length
    let endX = -1.5 * length
  // =====================================================
  // ENVIRONMENT
  // =====================================================
  var imageBasedLight: Entity? = nil
  if let environment {
    let iblEntity =
      Entity()
    iblEntity.components.set(
      ImageBasedLightComponent(
        source:
          .single(
            environment
          ),
        intensityExponent:
          LightingSettings
          .environmentExponent
      )
    )
    root.addChild(
      iblEntity
    )
    imageBasedLight =
      iblEntity
  }
  // =====================================================
  // GROUND
  // =====================================================
    let groundMargin: Float =
      6 * length
    let groundFarX =
      startX
      + groundMargin
      + CompareSettings.extraGroundLengths * length
  let groundNearX =
    endX
    - groundMargin
  let groundLength =
    groundFarX
    - groundNearX
  let groundCenterX =
    (groundFarX
      + groundNearX) / 2
  let groundWidth: Float =
    7.8947368421
    * length
  var groundMaterial =
    PhysicallyBasedMaterial()
  groundMaterial.baseColor =
    .init(
      tint:
        UIColor(
          hue:
            0.0,
          saturation:
            0.0,
          brightness:
            0.0,
          alpha:
            1.0
        )
    )
  groundMaterial.roughness =
    1.0
  groundMaterial.metallic =
    0.0
  groundMaterial.specular =
    0.0
  if let fadeImage =
    makeGroundFadeImage(),
    let fadeTexture =
      try? TextureResource(
        image:
          fadeImage,
        options:
          .init(
            semantic:
              .raw
          )
      )
  {
    var opacity =
      PhysicallyBasedMaterial
      .Opacity(
        floatLiteral:
          1.0
      )
    opacity.texture =
      .init(
        fadeTexture
      )
    groundMaterial.blending =
      .transparent(
        opacity:
          opacity
      )
  } else {
    appLog(
      "❌ Could not generate the ground fade texture"
    )
  }
  let ground =
    ModelEntity(
      mesh:
        .generatePlane(
          width:
            groundLength,
          depth:
            groundWidth
        ),
      materials: [groundMaterial]
    )
  ground.position =
    SIMD3<Float>(
      groundCenterX,
      -height / 2,
      0
    )
  if let imageBasedLight {
    ground.components.set(
      ImageBasedLightReceiverComponent(
        imageBasedLight:
          imageBasedLight
      )
    )
  }
  root.addChild(
    ground
  )
    
    // =====================================================
    // FINISH LINE (visible uniquement en mode comparaison)
    // =====================================================
    let poleFrontX =
      gridPosition(position: 1, width: width, length: length).x
      + CompareSettings.frontDirection * length / 2

    let finishLine = ModelEntity(
      mesh: .generatePlane(width: 0.12 * length, depth: 14 * width),
      materials: [UnlitMaterial(color: .white)]
    )
    finishLine.position = SIMD3<Float>(poleFrontX, -height / 2 + 0.002, 0)
    finishLine.components.set(OpacityComponent(opacity: 0))
    finishLine.isEnabled = false
    root.addChild(finishLine)
    
    // =====================================================
    // CREATE CAR SLOTS
    // =====================================================
    //
    // Une place est créée pour chaque position de 1 à
    // GridLayoutSettings.maxCars, occupée ou non par la course actuelle.
    // Changer de course ne fait plus que recolorer/masquer ces places :
    // la géométrie (route, caméra, rangées) ne bouge jamais.

    var spotlightsByPosition: [Int: Entity] = [:]
    var carsByPosition: [Int: Entity] = [:]
    var gridCarPositions: [GridCarPosition] = []

    let driversByNumber = Dictionary(
      lastWins: drivers.map { ($0.driverNumber, $0) }
    )

    let gridByPosition = Dictionary(
      lastWins: sortedGrid.map { ($0.position, $0) }
    )

    for slotPosition in 1...GridLayoutSettings.maxCars {

      let carPosition = gridPosition(
        position: slotPosition,
        width: width,
        length: length
      )

      let entry = gridByPosition[slotPosition]
      let driver = entry.flatMap { driversByNumber[$0.driverNumber] }
      let color = driver.map { UIColor(hex: $0.teamColour) } ?? .white

      let car = makeCar(
        from: template,
        color: color,
        center: center,
        imageBasedLight: imageBasedLight
      )

      car.position = carPosition
        
        // Zone de hit-test (boîte englobante) + cible de geste,
        // uniquement pour les places occupées.
        car.components.set(
          CollisionComponent(
            shapes: [
              .generateBox(size: SIMD3<Float>(length, height, width))
            ]
          )
        )
        if driver != nil {
          car.components.set(InputTargetComponent())
        }

      // Une place sans pilote pour cette course reste invisible.
      car.components.set(
        OpacityComponent(opacity: driver != nil ? 1.0 : 0.0)
      )

      root.addChild(car)
      carsByPosition[slotPosition] = car

      if let driver {

        gridCarPositions.append(
          GridCarPosition(position: slotPosition, x: carPosition.x)
        )

        appLog(
          "️ P\(slotPosition) → #\(driver.driverNumber) "
            + "\(driver.fullName) → \(driver.teamName)"
        )

      } else {
        appLog("⚪️ P\(slotPosition) → place vide pour cette course")
      }

      // Spot individuel, toujours créé (même sans pilote), pour garder
      // les mêmes rangées d'une course à l'autre.
      let spot = makeCarSpotlight(above: carPosition, length: length)
      root.addChild(spot)
      spotlightsByPosition[slotPosition] = spot
    }
  // =====================================================
  // TOP DOWN ROWS
  // =====================================================
  var topDownRows: [TopDownRow] = []
    let maxPosition = GridLayoutSettings.maxCars
  var rowStart =
    1
  while rowStart <= maxPosition {
    guard
      let spotA =
        spotlightsByPosition[
          rowStart
        ]
    else {
      rowStart += 2
      continue
    }
    var spots =
      [spotA]
    var xs =
      [
        spotA.position.x
      ]
    var positions =
      [
        rowStart
      ]
    if let spotB =
      spotlightsByPosition[
        rowStart + 1
      ]
    {
      spots.append(
        spotB
      )
      xs.append(
        spotB.position.x
      )
      positions.append(
        rowStart + 1
      )
    }
    topDownRows.append(
      TopDownRow(
        centerX:
          xs.reduce(
            0,
            +
          )
          / Float(
            xs.count
          ),
        spotlights:
          spots,
        positions:
          positions
      )
    )
    rowStart += 2
  }
  let topDownHeight =
    TopDownSettings
    .heightMultiplier
    * length
  // =====================================================
  // CAMERA
  // =====================================================
  let cameraEntity =
    PerspectiveCamera()
  cameraEntity.camera.near =
    0.1
  cameraEntity.camera.far =
    10000
  cameraEntity.camera
    .fieldOfViewOrientation =
    .vertical
  cameraEntity.camera
    .fieldOfViewInDegrees =
    68
  // =====================================================
  // NOMBRE DE LIGNES
  // =====================================================
  let numberOfRows =
    (numberOfCars
      + 1)
    / 2
  let rearX =
    -Float(
      max(
        numberOfRows - 1,
        0
      )
    )
    * length
    * 1.25
  _ = rearX
  // =====================================================
  // POSITION CAMERA
  // =====================================================
  let startY =
    height
    * 1.5
  let startZ: Float =
    0
  // =====================================================
  // TARGET
  // =====================================================
  let lookAhead =
    5.0 * length
  let target =
    SIMD3<Float>(
      startX
        + lookAhead,
      0,
      0
    )
  // =====================================================
  // CAMERA LOOK AT
  // =====================================================
  root.addChild(
    cameraEntity
  )
  cameraEntity.look(
    at:
      target,
    from:
      SIMD3<Float>(
        startX,
        startY,
        startZ
      ),
    relativeTo:
      root
  )
  // =====================================================
  // CAMERA ANIMATION
  // =====================================================
  let animationDuration: TimeInterval =
    15.0
  var endTransform =
    cameraEntity.transform
  endTransform.translation =
    SIMD3<Float>(
      endX,
      startY,
      0
    )
  // =====================================================
  // LIGHT RIG
  // =====================================================
  let lightRig =
    Entity()
  lightRig.position =
    SIMD3<Float>(
      startX,
      0,
      0
    )
  root.addChild(
    lightRig
  )
  addLighting(
    to:
      lightRig,
    length:
      length,
    height:
      height
  )
  var lightRigEnd =
    lightRig.transform
  lightRigEnd.translation =
    SIMD3<Float>(
      endX,
      0,
      0
    )
  // =====================================================
  // RETURN
  // =====================================================
  let cameraTravelSpeed =
    Float(
      abs(endX - startX)
    )
    / Float(animationDuration)

  return GridScene(
    root:
      root,
    camera:
      cameraEntity,
    cameraEnd:
      endTransform,
    lightRig:
      lightRig,
    lightRigEnd:
      lightRigEnd,
    cameraDuration:
      animationDuration,
    cameraStartX:
      startX,
    cameraTravelSpeed:
      cameraTravelSpeed,
    cameraEndX:
      endX,
    topDownRows:
      topDownRows,
    topDownHeight:
      topDownHeight,
    gridCarPositions:
      gridCarPositions,
    carsByPosition:
      carsByPosition,
    carLength: length,
    carWidth: width,
    finishLine: finishLine
  )
}
