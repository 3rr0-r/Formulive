//
//  ServerBootstrap.swift
//  Formulive
//
//  Démarrage du transport `.envelope` : liste signée des clés du serveur, puis identité de l'installation.
//  Sans effet dans les autres dispositions.
//

import Foundation

nonisolated enum ServerBootstrap {
    /// Identifiant de débogage de la préproduction : variable d'environnement du schéma Xcode, jamais dans le dépôt ni en production.
    static var debugCredential: String? {
        #if DEBUG
        ProcessInfo.processInfo.environment["FORMULIVE_DEBUG_CREDENTIAL"].flatMap { $0.isEmpty ? nil : $0 }
        #else
        nil
        #endif
    }

    /// Met à jour les clés (échec toléré : on garde les clés embarquées ou la dernière liste vérifiée), puis enregistre l'installation.
    static func start() async {
        guard AppServerConfig.layout == .envelope else { return } // la configuration, pas l'environnement : les tests le remplacent
        ServerEnvironment.current.envelopeKeys = ServerKeyStore.current()
        _ = try? await ServerKeyStore.refresh()
        do {
            let signer = try await ServerInstallSigner.bootstrap(
                api: ServerInstallClient(), attest: debugCredential == nil ? ServerAppAttest.ifSupported : nil, debugCredential: debugCredential)
            ServerEnvironment.current.signer = signer
        } catch {
            appReportError("Installation non enregistrée : \((error as? URLError)?.localizedDescription ?? "erreur")")
        }
    }
}
