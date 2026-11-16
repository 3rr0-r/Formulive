//
// FormuliveApp.swift
// Formulive
//

import SwiftUI
import Observation
import Foundation

// ============================================================
// CONFIGURATION GLOBALE DU SERVEUR — modifier uniquement ici
// ============================================================
// Remplir ces valeurs localement, sans les transmettre avec CircuitView.
// host : IP ou domaine seul, sans http://, port ni chemin.
// Ports : utiliser les ports EXTERNES configurés sur le routeur.
// Mettre nil pour utiliser le port standard du protocole (HTTP / HTTPS).
nonisolated enum AppServerConfig {
    static let scheme = "http"
    static let host = "88.183.250.135"
    static let openF1Port: Int? = 16386
    static let archivesPort: Int? = 16384
    static let strategyPort: Int? = 16385
    static let mapsPort: Int? = 16387
    static let strategyEnabled = true

    static func baseURL(port: Int?, path: String) -> String {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        components.path = path
        return components.string ?? ""
    }

    static var openF1BaseURL: String {
        baseURL(port: openF1Port, path: "/v1")
    }

    static var archivesBaseURL: String {
        baseURL(port: archivesPort, path: "/v1")
    }

    // nil conserve les prévisions intégrées sans appeler le serveur stratégie.
    static var strategyForecastURLTemplate: String? {
        guard strategyEnabled else { return nil }
        return baseURL(port: strategyPort, path: "/forecasts")
            + "?session_key={session_key}&at={at}"
    }
    
    static var dataServerBaseURL: String {
        baseURL(port: mapsPort, path: "")
    }
}

@Observable
final class F1Selection {
    var selectedYear: Int = 2026
    var selectedSessionKey: Int? = nil
}

@main
struct FormuliveApp: App {
    @State private var f1Selection = F1Selection()

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environment(f1Selection)
        }
    }
}
