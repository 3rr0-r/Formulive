//
//  ServerIdentity.swift
//  Formulive
//
//  Identifiant anonyme d'installation envoyé en `X-Device-ID` (limite de débit par appareil, API.md 2026-11-19).
//

import Foundation
import Security

nonisolated enum ServerIdentity {
    private static let fallbackKey = "formulive.device-id.fallback"
    private static let base: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "formulive.device-id",
        kSecAttrAccount as String: "device-id",
    ]

    /// UUID généré une fois, conservé dans le Keychain (sans iCloud), jamais lié à l'utilisateur.
    static let deviceID: String = {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecSuccess, let data = out as? Data, let id = String(data: data, encoding: .utf8), !id.isEmpty {
            return id
        }
        let id = UUID().uuidString.lowercased()
        // On n'écrit que si l'élément n'existe pas : un Keychain verrouillé (lancement avant le premier déverrouillage)
        // ne doit pas fabriquer un second identifiant pour le même appareil.
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = Data(id.utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            if SecItemAdd(add as CFDictionary, nil) == errSecSuccess { return id }
        }
        // Keychain refusé ou illisible : garder le même identifiant d'un lancement à l'autre, sinon la limite par appareil est contournée.
        if let saved = UserDefaults.standard.string(forKey: fallbackKey), !saved.isEmpty { return saved }
        UserDefaults.standard.set(id, forKey: fallbackKey)
        return id
    }()
}
