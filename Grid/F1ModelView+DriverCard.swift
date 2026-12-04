//
//  F1ModelView+DriverCard.swift
//  Sélection d'une voiture et carte du pilote.
//

import ModelIO
import RealityKit
import SwiftUI
import simd

extension F1ModelView {
    // Remonte la hiérarchie jusqu'à la voiture (le hit peut tomber sur un enfant).
    func carPosition(of entity: Entity) -> Int? {
      var node: Entity? = entity
      while let current = node {
        if let hit = carsByPosition.first(where: { $0.value === current }) {
          return hit.key
        }
        node = current.parent
      }
      return nil
    }

    func formatLapTime(_ seconds: Double) -> String {
      let minutes = Int(seconds) / 60
      let rest = seconds - Double(minutes * 60)
      return String(format: "%d:%06.3f", minutes, rest)
    }

    @MainActor
    func handleCarTap(_ tapped: Entity) {

        // Uniquement en mode défilement
        // (jamais pendant les animations).
        guard isTopDownActive,
            !isTraveling,
            !isCompareTransitioning,
            let position = carPosition(of: tapped),
            let entry = currentGrid.first(where: { $0.position == position })
        else {
            return
        }

        // -------------------------------------------------
        // Ce tap correspond à une voiture :
        // on annule donc un éventuel dismiss général.
        // -------------------------------------------------

        cardDismissTask?.cancel()
        cardDismissTask = nil

        // -------------------------------------------------
        // Construction des informations du pilote
        // -------------------------------------------------

        let driver = currentDrivers.first {
            $0.driverNumber == entry.driverNumber
        }

        let poleTime = currentGrid
            .compactMap { $0.lapDuration }
            .filter { $0 > 0 }
            .min()

        var lapText = "—"
        var gapText = "—"

        if let time = entry.lapDuration, time > 0 {

            lapText = formatLapTime(time)

            if let poleTime {

                let delta = time - poleTime

                gapText =
                    delta < 0.0005
                    ? "Pole"
                    : String(format: "+%.3f s", delta)
            }
        }

        let newCard = DriverCard(
            position: position,
            driverNumber: entry.driverNumber,
            name: driver?.fullName ?? "Pilote #\(entry.driverNumber)",
            team: driver?.teamName ?? "",
            teamColor: driver.map {
                UIColor(hex: $0.teamColour)
            } ?? .white,
            lapTime: lapText,
            gap: gapText
        )

        // -------------------------------------------------
        // Détermine la rangée de la voiture sélectionnée
        // -------------------------------------------------

        guard let targetRowIndex = topDownRows.firstIndex(
            where: {
                $0.positions.contains(position)
            }
        ) else {
            return
        }

        // -------------------------------------------------
        // Si la voiture est sur une autre rangée :
        // on déplace automatiquement la caméra.
        // -------------------------------------------------

        if targetRowIndex != currentRowIndex {

            // La carte apparaît immédiatement.
            showDriverCard(newCard)

            // Puis la caméra se déplace vers la rangée.
            snapToRow(targetRowIndex)

            return
        }

        // -------------------------------------------------
        // Même rangée :
        // transition du contenu de la carte.
        // -------------------------------------------------

        if selectedCard != nil {

            transitionDriverCard(to: newCard)

        } else {

            // Première ouverture
            selectedCard = newCard
            driverCardContentOpacity = 1.0
        }
    }
    @MainActor
    func showDriverCard(_ newCard: DriverCard) {
        cardDismissTask?.cancel()
        cardDismissTask = nil

        selectedCard = newCard
        driverCardContentOpacity = 1.0
    }
    @MainActor
    func transitionDriverCard(to newCard: DriverCard) {

        cardDismissTask?.cancel()
        cardDismissTask = nil

        // -------------------------------------------------
        // 1. Ancien contenu -> noir
        // -------------------------------------------------

        withAnimation(.easeOut(duration: 0.16)) {
            driverCardContentOpacity = 0.0
        }

        // -------------------------------------------------
        // 2. On attend que l'ancien contenu soit invisible
        // -------------------------------------------------

        Task { @MainActor in

            try? await Task.sleep(
                nanoseconds: 160_000_000
            )

            guard !Task.isCancelled else {
                return
            }

            // -------------------------------------------------
            // 3. Remplacement des informations
            // -------------------------------------------------

            selectedCard = newCard

            // -------------------------------------------------
            // 4. Nouveau contenu -> apparition
            // -------------------------------------------------

            withAnimation(.easeIn(duration: 0.20)) {
                driverCardContentOpacity = 1.0
            }
        }
    }
    
    // MARK: - Compare mode
}
