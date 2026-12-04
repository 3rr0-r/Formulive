//
//  ServerPinning.swift
//  Formulive
//
//  Épinglage de la clé publique (SPKI) du serveur — API.md, « TLS and certificate pinning ».
//  Contrairement à l'ancienne empreinte du certificat feuille, l'empreinte SPKI survit au renouvellement
//  d'un certificat tant que la clé privée reste la même (`certbot renew --reuse-key`).
//

import Foundation
import Security
import CryptoKit

nonisolated enum ServerPinning {
    /// SHA-256 (base64) du SubjectPublicKeyInfo d'un certificat DER. Identique à
    /// `openssl x509 -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64`.
    static func spkiHash(certificateDER der: Data) -> String? {
        spki(in: der).map { Data(SHA256.hash(data: $0)).base64EncodedString() }
    }

    /// Vrai si l'un des certificats de la chaîne a une clé publique épinglée.
    static func chainMatches(_ chain: [Data], pins: [String]) -> Bool {
        let wanted = Set(pins.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        return chain.contains { spkiHash(certificateDER: $0).map(wanted.contains) ?? false }
    }

    /// L'épinglage ne s'applique qu'avec la clé courante ET une clé de secours : une seule empreinte
    /// verrouillerait tous les utilisateurs à la première rotation de clé.
    static func isEnforced(pins: [String], minimum: Int) -> Bool {
        Set(pins).count >= max(minimum, 2)
    }

    /// Les octets du SubjectPublicKeyInfo (élément DER complet) d'un certificat X.509 DER.
    static func spki(in der: Data) -> Data? {
        let bytes = [UInt8](der)
        guard let certificate = element(in: bytes, at: 0), certificate.tag == 0x30,
              let tbs = element(in: bytes, at: certificate.header), tbs.tag == 0x30 else { return nil }
        var offset = certificate.header + tbs.header // premier champ du TBSCertificate
        if let version = element(in: bytes, at: offset), version.tag == 0xA0 { offset = version.end }
        // serialNumber, signature, issuer, validity, subject
        for _ in 0..<5 {
            guard let skipped = element(in: bytes, at: offset) else { return nil }
            offset = skipped.end
        }
        guard let info = element(in: bytes, at: offset), info.tag == 0x30 else { return nil }
        return Data(bytes[offset..<info.end])
    }

    /// Un élément DER (tag, longueur) : taille de l'en-tête et fin de l'élément.
    private static func element(in bytes: [UInt8], at offset: Int) -> (tag: UInt8, header: Int, end: Int)? {
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        var length = Int(bytes[offset + 1])
        var header = 2
        if length & 0x80 != 0 {
            let count = length & 0x7F
            guard (1...4).contains(count), offset + 2 + count <= bytes.count else { return nil }
            length = bytes[(offset + 2)..<(offset + 2 + count)].reduce(0) { $0 << 8 | Int($1) }
            header = 2 + count
        }
        let end = offset + header + length
        guard end <= bytes.count else { return nil }
        return (bytes[offset], header, end)
    }
}

nonisolated final class ServerTrustDelegate: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        let environment = ServerEnvironment.current
        // Sans épinglage actif : évaluation système normale (certificat signé par une CA).
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host == environment.host,
              ServerPinning.isEnforced(pins: environment.spkiPins, minimum: environment.minimumPins),
              let trust = space.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        // La chaîne doit d'abord être valide pour le système : une clé épinglée ne rend pas un certificat expiré ou étranger acceptable.
        guard SecTrustEvaluateWithError(trust, nil) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let chain = ((SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []).map { SecCertificateCopyData($0) as Data }
        if ServerPinning.chainMatches(chain, pins: environment.spkiPins) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            appReportError("TLS : clé publique du serveur non épinglée")
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
