//
//  F1ModelView+Pickers.swift
//  Sélecteurs d'année et de course.
//

import ModelIO
import RealityKit
import SwiftUI
import simd

extension F1ModelView {
  // MARK: - Year Picker
  var yearPicker: some View {
    Menu {
      ForEach(
        (2023...2026).reversed(),
        id: \.self
      ) { year in
        Button(String(year)) {
            f1Selection.selectedYear =
            year
        }
      }
    } label: {
      HStack {
          Text(
              String(f1Selection.selectedYear)
          )
        Image(
          systemName:
            "chevron.down"
        )
      }
      .padding(
        .horizontal,
        14
      )
      .padding(
        .vertical,
        8
      )
      .background(
        .ultraThinMaterial,
        in: Capsule()
      )
    }
    .foregroundStyle(.white)
  }
  // MARK: - Race Picker
    var racePicker: some View {

        Menu {

            ForEach(raceEntries) { entry in

                Button {
                    guard !entry.isDisabled else {
                        return
                    }

                    f1Selection.selectedSessionKey = entry.id

                } label: {

                    Text(entry.label)
                        .foregroundStyle(
                            entry.isDisabled
                                ? .secondary
                                : .primary
                        )
                }
                .disabled(entry.isDisabled)
            }

        } label: {

            HStack {

                Text(
                    selectedRaceLabel
                        ?? "Choisir une course"
                )

                Image(
                    systemName:
                        "chevron.down"
                )
            }
            .padding(
                .horizontal,
                14
            )
            .padding(
                .vertical,
                8
            )
            .background(
                .ultraThinMaterial,
                in: Capsule()
            )
        }
        .foregroundStyle(.white)
    }
  // Une ligne du menu déroulant :
  // soit une course simple,
  // soit une manche sprint.
    struct RaceEntry:
        Identifiable
    {
        let id: Int
        let label: String
        let isDisabled: Bool
    }
    
}
