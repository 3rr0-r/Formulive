//
//  OpenF1Endpoint.swift
//  Formulive
//
//  Created by Axel Chausse on 23/09/2026.
//

import Foundation

enum OpenF1Endpoint: String, CaseIterable {

    case carData = "car_data"
    case championshipDrivers = "championship_drivers"
    case championshipTeams = "championship_teams"
    case drivers = "drivers"
    case intervals = "intervals"
    case laps = "laps"
    case location = "location"
    case meetings = "meetings"
    case overtakes = "overtakes"
    case pit = "pit"
    case position = "position"
    case raceControl = "race_control"
    case sessions = "sessions"
    case sessionResult = "session_result"
    case startingGrid = "starting_grid"
    case stints = "stints"
    case teamRadio = "team_radio"
    case weather = "weather"
}
