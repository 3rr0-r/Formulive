// CircuitView+Paddock.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

extension CircuitView {
    func circuitInfoCard(
        _ circuit: FIACircuit
    ) -> some View {
        CircuitFactsInfographic(
            circuit: circuit,
            facts: circuitFactsByID[circuitIdentifier(circuit)],
            loadingError: circuitFactsError,
            detent: $circuitInfoDetent
        )
    }

    @MainActor
    func loadInfographicStatistics(for circuits: [FIACircuit]) {
        do {
            let catalog: CircuitFactsCollection
            if let cached = circuitFactsCatalog {
                catalog = cached
            } else {
                catalog = try CircuitFactsLoader.load()
                circuitFactsCatalog = catalog
            }

            var prepared: [String: CircuitFactsSnapshot] = [:]
            for circuit in circuits {
                guard let record = CircuitFactsLoader.matching(
                    circuit,
                    in: catalog
                ) else { continue }

                prepared[circuitIdentifier(circuit)] = CircuitFactsSnapshot(
                    record: record,
                    upToYear: circuit.metadata.year,
                    sourceSeason: catalog.season
                )
            }
            circuitFactsByID = prepared
            circuitFactsError = nil
        } catch {
            // Statistics errors do not prevent the circuit from rendering.
            // No Melbourne constants are used as a fallback for another track.
            circuitFactsByID = [:]
            circuitFactsError = "Unable to load circuitinfos.json: "
                + error.localizedDescription
        }
    }

    // ========================================================
    // MARK: - FILTER ANIMATIONS
    // ========================================================

    @MainActor
    func updateOverlayAnimationTargets(animated: Bool) {
        let sectorTarget = activeFilters.contains(.sectors) ? 1.0 : 0.0
        let straightTarget = activeFilters.contains(.straightMode) ? 1.0 : 0.0
        let controlTarget = activeFilters.contains(.controlLine) ? 1.0 : 0.0
        let cornerTarget = activeFilters.contains(.corners) ? 1.0 : 0.0
        let speedTarget = activeFilters.contains(.speedTrap) ? 1.0 : 0.0
        let overtakeTarget = activeFilters.contains(.overtake) ? 1.0 : 0.0

        if !animated {
            var transaction = Transaction()
            transaction.animation = nil

            withTransaction(transaction) {
                sectorProgress = sectorTarget
                straightModeProgress = straightTarget
                controlLineProgress = controlTarget
                cornerProgress = cornerTarget
                speedTrapProgress = speedTarget
                overtakeProgress = overtakeTarget
            }

            return
        }

        withAnimation(.easeInOut(duration: 0.78)) {
            sectorProgress = sectorTarget
        }

        withAnimation(.easeInOut(duration: 0.72)) {
            straightModeProgress = straightTarget
        }

        withAnimation(.easeOut(duration: 0.30)) {
            controlLineProgress = controlTarget
        }

        // The internal Canvas reveal uses lap fraction to stagger corners.
        withAnimation(.linear(duration: 1.05)) {
            cornerProgress = cornerTarget
        }

        withAnimation(.easeOut(duration: 0.32)) {
            speedTrapProgress = speedTarget
        }

        // OT markers also follow the lap order if both are shown.
        withAnimation(.linear(duration: 0.72)) {
            overtakeProgress = overtakeTarget
        }
    }


    /// Animates every currently active data overlay together, using one
    /// bounded duration. This is used only by the circuit-change transition so
    /// all data is guaranteed to be gone before the old track starts erasing,
    /// and restored only after the new circuit is fully drawn.
    @MainActor
    func animateAllDataOverlays(
        visible: Bool,
        duration: Double
    ) {
        let sectorTarget =
            visible && activeFilters.contains(.sectors) ? 1.0 : 0.0

        let straightTarget =
            visible && activeFilters.contains(.straightMode) ? 1.0 : 0.0

        let controlTarget =
            visible && activeFilters.contains(.controlLine) ? 1.0 : 0.0

        let cornerTarget =
            visible && activeFilters.contains(.corners) ? 1.0 : 0.0

        let speedTarget =
            visible && activeFilters.contains(.speedTrap) ? 1.0 : 0.0

        let overtakeTarget =
            visible && activeFilters.contains(.overtake) ? 1.0 : 0.0

        withAnimation(.easeInOut(duration: duration)) {
            sectorProgress = sectorTarget
            straightModeProgress = straightTarget
        }

        withAnimation(.easeOut(duration: min(duration, 0.30))) {
            controlLineProgress = controlTarget
            speedTrapProgress = speedTarget
        }

        // Corner / OT reveal is already staggered in Canvas according to lap
        // fraction, so a linear master progress preserves that progression.
        withAnimation(.linear(duration: duration)) {
            cornerProgress = cornerTarget
            overtakeProgress = overtakeTarget
        }
    }

    func sleepForTransition(_ duration: Double) async throws {
        guard duration > 0 else { return }

        try await Task.sleep(
            nanoseconds:
                UInt64(
                    duration
                    * 1_000_000_000
                )
        )
    }

    // ========================================================
    // MARK: - PADDOCK OPEN / CLOSE
    // ========================================================

    func openPaddock() {
        guard !isPaddockExpanded,
              pitFacilities?.f1Garages != nil else {
            return
        }

        isFilterPopoverPresented = false
        isCircuitInfoPresented = false
        circuitInfoDetent = .medium
        isPaddockExpanded = true
        paddockPanX = 0
        dragStartPanX = 0
        isDraggingPaddock = false
        garageOpacity = 0
        pitstopOpacity = 0

        withAnimation(.easeInOut(duration: 0.75)) {
            zoomProgress = 1
        }

        withAnimation(.easeOut(duration: 0.20).delay(0.50)) {
            garageOpacity = 1
        }

        withAnimation(.easeOut(duration: 0.20).delay(0.78)) {
            pitstopOpacity = 1
        }
    }

    func closePaddock() {
        guard isPaddockExpanded else { return }

        isDraggingPaddock = false
        dragStartPanX = 0

        withAnimation(.easeIn(duration: 0.12)) {
            garageOpacity = 0
            pitstopOpacity = 0
        }

        withAnimation(.easeInOut(duration: 0.70).delay(0.05)) {
            zoomProgress = 0
            paddockPanX = 0
        }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)

            if zoomProgress < 0.01 {
                isPaddockExpanded = false
            }
        }
    }

    // ========================================================
    // MARK: - PADDOCK DRAG
    // ========================================================

    func updatePaddockDrag(
        _ value: DragGesture.Value,
        size: CGSize
    ) {
        guard let facilities = pitFacilities,
              let building = facilities.f1Garages,
              let metrics = PaddockZoomMetrics.make(
                trackPoints: trackPoints,
                pitLanePoints: pitLanePoints,
                building: building,
                garageCount: facilities.physicalGarageCount,
                size: size,
                buildingDisplayOffset: garageDisplayOffset
              ) else {
            return
        }

        if !isDraggingPaddock {
            isDraggingPaddock = true
            dragStartPanX = paddockPanX
        }

        let rawPosition = dragStartPanX + value.translation.width

        let newPosition = rubberBandedPan(
            rawPosition,
            limit: metrics.maxPanX,
            viewportWidth: size.width
        )

        var transaction = Transaction()
        transaction.animation = nil

        withTransaction(transaction) {
            paddockPanX = newPosition
        }
    }

    func endPaddockDrag(
        _ value: DragGesture.Value,
        size: CGSize
    ) {
        guard let facilities = pitFacilities,
              let building = facilities.f1Garages,
              let metrics = PaddockZoomMetrics.make(
                trackPoints: trackPoints,
                pitLanePoints: pitLanePoints,
                building: building,
                garageCount: facilities.physicalGarageCount,
                size: size,
                buildingDisplayOffset: garageDisplayOffset
              ) else {
            isDraggingPaddock = false
            return
        }

        let momentum = (
            value.predictedEndTranslation.width
            - value.translation.width
        ) * 0.22

        let projected = dragStartPanX + value.translation.width + momentum
        let target = min(max(projected, -metrics.maxPanX), metrics.maxPanX)

        isDraggingPaddock = false

        withAnimation(
            .spring(
                response: 0.38,
                dampingFraction: 0.80,
                blendDuration: 0.08
            )
        ) {
            paddockPanX = target
        }
    }

    func rubberBandDistance(
        _ distance: CGFloat,
        dimension: CGFloat
    ) -> CGFloat {
        let constant: CGFloat = 0.55
        let safeDimension = max(dimension, 1)

        return (distance * constant * safeDimension)
            / (safeDimension + constant * distance)
    }

    func rubberBandedPan(
        _ rawValue: CGFloat,
        limit: CGFloat,
        viewportWidth: CGFloat
    ) -> CGFloat {
        let dimension = max(viewportWidth * 0.45, 1)

        if rawValue > limit {
            let overflow = rawValue - limit
            return limit + rubberBandDistance(overflow, dimension: dimension)
        }

        if rawValue < -limit {
            let overflow = -limit - rawValue
            return -limit - rubberBandDistance(overflow, dimension: dimension)
        }

        return rawValue
    }

    // ========================================================
    // MARK: - OPENF1 TEAM COLORS
    // ========================================================

}
