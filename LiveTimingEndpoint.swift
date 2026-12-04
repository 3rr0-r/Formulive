//
//  LiveTimingEndpoint.swift
//  Formulive
//

import Foundation

/// Topics de `/v1/<topic>` réellement servis par le serveur d'archives (API.md).
enum LiveTimingEndpoint: String, CaseIterable {
    case drivers
    case sessions
    case calendar
    case startingGrid = "starting_grid"
    case championshipDrivers = "championship_drivers"
    case championshipTeams = "championship_teams"
    case sessionResult = "session_result"
}
