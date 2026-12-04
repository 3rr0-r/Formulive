//
//  ServerEnvelope.swift
//  Formulive
//
//  Chiffrement applicatif `POST /v1/e` (API.md, « Application-layer encryption »), disposition `.envelope`.
//  HPKE RFC 9180 : DHKEM(X25519, HKDF-SHA256), HKDF-SHA256, AES-256-GCM. `info` = « formulive/req/v1 » ;
//  données associées = identifiant d'installation, horodatage, nonce. Texte clair compressé puis rembourré
//  à un multiple de 256 octets. La réponse est chiffrée avec une clé exportée du même contexte HPKE.
//  Les octets que API.md laisse ouverts (en-têtes d'installation, jonction des données associées) sont
//  regroupés ici et décrits dans SERVER_MEMO_ENVELOPE.md : les vecteurs de test du serveur (tâche 1.4) les fixeront.
//

import Foundation
import CryptoKit

nonisolated struct ServerEnvelopeKey: Sendable, Equatable {
    let kid: String
    /// Clé publique X25519 brute (32 octets).
    let publicKey: Data
}

/// Identité de l'installation : identifiant, jeton d'accès et assertion App Attest de chaque requête.
nonisolated protocol ServerRequestSigner: Sendable {
    var installID: String { get }
    /// Jeton d'accès valide (renouvelé au besoin) ; `refresh` force un renouvellement après un `401 token_expired`.
    func accessToken(refresh: Bool) async throws -> String
    /// Assertion App Attest sur `message` (le serveur vérifie SHA-256(message) comme `clientDataHash`).
    func sign(_ message: Data) async throws -> Data
}

nonisolated enum ServerEnvelope {
    static let info = Data("formulive/req/v1".utf8)
    static let responseLabel = Data("formulive/resp/v1".utf8)
    static let blockSize = 256
    static let contentType = "application/octet-stream"
    static let path = "/v1/e"
    /// Au-delà, le serveur répond `413` (API.md : 10 Mo de réponse intérieure au plus).
    static let maxReplyBytes = 10 * 1024 * 1024
    static let suite = HPKE.Ciphersuite(kem: .Curve25519_HKDF_SHA256, kdf: .HKDF_SHA256, aead: .AES_GCM_256)

    /// En-têtes externes, dans l'ordre d'API.md (tableau « Wire request »).
    enum Header {
        static let install = "X-F1-Install"
        static let timestamp = "X-F1-Timestamp"
        static let nonce = "X-F1-Nonce"
        static let assertion = "X-F1-Assertion"
        static let kid = "X-F1-Kid"
        static let enc = "X-F1-Enc"
        static let serverTime = "X-F1-Server-Time"
    }

    /// Routes servies en clair par la même machine : jamais dans l'enveloppe.
    /// `/v1/install/*` : la préproduction les sert en HTTP clair (curl 2026-11-23 : 200 / 401 sans enveloppe) ; l'enveloppe les refuse en 400.
    // shortcut: à confirmer avec le serveur pour la production (API.md ne dit pas si l'enregistrement passe par l'enveloppe).
    static let plainPaths: Set<String> = ["/healthz", "/v1/keys", "/v1/meta/app", "/v1/install/challenge", "/v1/install/register", refreshPath, logoutPath]
    /// En-tête de l'enregistrement de débogage, envoyé en clair à l'extérieur (préproduction seulement).
    static let debugHeader = "X-F1-Debug"
    /// Renouvellement du jeton : signé, mais sans jeton d'accès (il est périmé).
    static let refreshPath = "/v1/auth/refresh"
    /// Déconnexion : même forme que le renouvellement ; rend une paire de jetons anonyme neuve.
    static let logoutPath = "/v1/auth/logout"
    /// Routes acceptées sans assertion : l'enregistrement lui-même.
    static let anonymousPaths: Set<String> = ["/v1/install/challenge", "/v1/install/register"]
    /// Fichiers de plusieurs centaines de Mo : un jeton signé (`POST /v1/files/issue`) puis `GET /files/<jeton>` en direct.
    static let largeFilePrefixes = ["/v1/fia/resource/", "/v1/fia/map/"]
    static let filesIssuePath = "/v1/files/issue"

    /// Requête intérieure : `{"method","path","query","content_type","body"}` dans cet ordre (corps en base64url).
    struct Request: Sendable, Equatable {
        var method: String
        var path: String
        var query: String
        var contentType: String
        var body: Data

        /// JSON écrit à la main : l'ordre des champs est fixé par API.md.
        func json() -> Data {
            func quoted(_ text: String) -> String {
                let data = (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8)
                return String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
            }
            let text = "{\"method\":\(quoted(method)),\"path\":\(quoted(path)),\"query\":\(quoted(query)),"
                + "\"content_type\":\(quoted(contentType)),\"body\":\(quoted(base64URL(body)))}"
            return Data(text.utf8)
        }
    }

    /// Réponse intérieure : `{"status","headers","body"}`, corps en base64url.
    struct Reply: Sendable, Equatable {
        var status: Int
        var headers: [String: String]
        var body: Data

        static func decode(_ json: Data) throws -> Reply {
            struct Wire: Decodable { let status: Int; let headers: [String: String]?; let body: String? }
            let wire = try JSONDecoder().decode(Wire.self, from: json)
            let body = (wire.body ?? "").isEmpty ? Data() : Data(base64URL: wire.body ?? "")
            guard let body else { throw URLError(.cannotParseResponse) }
            return Reply(status: wire.status, headers: wire.headers ?? [:], body: body)
        }
    }

    /// Requête réseau prête à partir, et de quoi lire sa réponse.
    struct Sealed: Sendable {
        let request: URLRequest
        let responseKey: SymmetricKey
        /// Données associées de la requête, reprises telles quelles pour la réponse (elle ne peut pas être rejouée ailleurs).
        let associatedData: Data
        /// Octets de l'assertion : `method + path + timestamp + nonce + SHA-256(JSON intérieur)`.
        let signedMessage: Data
    }

    // MARK: Horloge du serveur (seule horloge qui compte)

    /// Écart en millisecondes entre l'horloge du serveur et celle de l'appareil.
    static let clockOffset = Locked(0)
    static func nowMillis() -> Int { Int((Date().timeIntervalSince1970 * 1000).rounded()) + clockOffset.value }
    /// Recale l'horloge sur `X-F1-Server-Time` (millisecondes Unix) d'une réponse `408`. Faux si l'en-tête manque ou est illisible.
    @discardableResult
    static func adjustClock(from response: HTTPURLResponse, now: Date = Date()) -> Bool {
        guard let header = response.value(forHTTPHeaderField: Header.serverTime), let millis = Double(header), millis.isFinite else { return false }
        clockOffset.value = Int((millis - now.timeIntervalSince1970 * 1000).rounded())
        return true
    }

    /// Corps `401` en clair de API.md : `{"error":"token_expired",…}`.
    static func isTokenExpired(_ body: Data) -> Bool {
        (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? String == "token_expired"
    }

    // MARK: Format

    /// `uint16be(len(install)) ‖ install(UTF-8) ‖ uint64be(timestamp ms) ‖ nonce(16 octets bruts)`, dans les deux sens.
    static func associatedData(installID: String, timestampMillis: Int, nonce: Data) -> Data {
        let install = Data(installID.utf8)
        var out = Data()
        withUnsafeBytes(of: UInt16(install.count).bigEndian) { out.append(contentsOf: $0) }
        out.append(install)
        withUnsafeBytes(of: UInt64(timestampMillis).bigEndian) { out.append(contentsOf: $0) }
        out.append(nonce)
        return out
    }

    /// Octets dont l'assertion signe le condensat : `method + path + timestamp + nonce + SHA-256(JSON intérieur)`.
    /// À confirmer par le serveur (SERVER_TASKS rev 5) : concaténation brute, horodatage en texte décimal, nonce en octets bruts.
    static func signedMessage(method: String, path: String, timestampMillis: Int, nonce: Data, inner: Data) -> Data {
        Data(method.utf8) + Data(path.utf8) + Data(String(timestampMillis).utf8) + nonce + Data(SHA256.hash(data: inner))
    }

    static func randomNonce() -> Data {
        Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// `[drapeaux:1][longueur:4 grand-boutiste][contenu]` puis rembourrage PKCS#7 jusqu'à un multiple de 256 octets
    /// (1 à 256 octets, toujours ajoutés, chacun valant la longueur du rembourrage).
    /// Drapeau bit 0 = contenu compressé en zlib (RFC 1950) ; la longueur est toujours celle du JSON **non compressé**
    /// (vecteur B du serveur : `a1` = 161 pour un contenu de 149 octets compressés). On compresse avant de chiffrer, jamais après.
    static func frame(_ payload: Data) -> Data {
        if payload.count > 128, let packed = zlibCompress(payload), packed.count < payload.count {
            return framed(flags: 1, content: packed, length: payload.count)
        }
        return framed(flags: 0, content: payload, length: payload.count)
    }

    /// Même cadre avec un drapeau, un contenu et une longueur imposés (vecteurs de test).
    static func framed(flags: UInt8, content: Data, length: Int? = nil) -> Data {
        var out = Data([flags])
        withUnsafeBytes(of: UInt32(length ?? content.count).bigEndian) { out.append(contentsOf: $0) }
        out.append(content)
        let padding = padLength(for: out.count)
        out.append(Data(repeating: UInt8(truncatingIfNeeded: padding), count: padding))
        return out
    }

    /// Longueur du rembourrage, 1…256 : une taille déjà multiple de 256 reçoit 256 octets. L'octet de rembourrage vaut la longueur,
    /// 256 s'écrivant 0x00.
    // shortcut: API.md écrit « 1–256 » sans dire comment 256 tient dans un octet ; à faire confirmer par le serveur.
    static func padLength(for size: Int) -> Int { blockSize - size % blockSize }

    /// Le contenu s'étend de l'octet 5 au rembourrage ; la longueur annoncée est celle du JSON décompressé et sert de contrôle.
    static func unframe(_ plain: Data) throws -> Data {
        let bytes = [UInt8](plain)
        guard bytes.count >= 6, bytes[0] & ~1 == 0, let last = bytes.last else { throw URLError(.cannotParseResponse) }
        let pad = last == 0 ? blockSize : Int(last)
        guard pad <= bytes.count - 5 else { throw URLError(.cannotParseResponse) }
        let length = bytes[1..<5].reduce(0) { $0 << 8 | Int($1) }
        let content = Data(bytes[5..<(bytes.count - pad)])
        let out = bytes[0] & 1 == 1 ? try zlibDecompress(content) : content
        guard out.count == length else { throw URLError(.cannotParseResponse) }
        return out
    }

    // MARK: zlib (RFC 1950) autour du DEFLATE d'Apple

    /// `COMPRESSION_ZLIB` produit du DEFLATE brut : on y ajoute l'en-tête et la somme Adler-32 pour qu'un `zlib.decompress` standard le lise.
    static func zlibCompress(_ data: Data) -> Data? {
        guard let raw = try? (data as NSData).compressed(using: .zlib) as Data else { return nil }
        var out = Data([0x78, 0x9C])
        out.append(raw)
        withUnsafeBytes(of: adler32(data).bigEndian) { out.append(contentsOf: $0) }
        return out
    }

    /// Accepte le format zlib comme le DEFLATE brut.
    static func zlibDecompress(_ data: Data) throws -> Data {
        var body = data
        if data.count >= 6, data[data.startIndex] & 0x0F == 8,
           (Int(data[data.startIndex]) << 8 | Int(data[data.startIndex + 1])) % 31 == 0 {
            body = data.dropFirst(2).dropLast(4)
        }
        return try (Data(body) as NSData).decompressed(using: .zlib) as Data
    }

    static func adler32(_ data: Data) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % 65_521
            b = (b + a) % 65_521
        }
        return b << 16 | a
    }

    // MARK: Envoi et lecture

    static func seal(method: String, url: URL, contentType: String?, body: Data?, key: ServerEnvelopeKey,
                     installID: String, accessToken: String?, outerHeaders: [String: String] = [:], timestampMillis: Int, nonce: Data,
                     sign: ((Data) async throws -> Data)? = nil, endpoint: URL) async throws -> Sealed {
        guard let publicKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: key.publicKey) else {
            throw URLError(.serverCertificateUntrusted)
        }
        var sender = try HPKE.Sender(recipientKey: publicKey, ciphersuite: suite, info: info)
        let inner = Request(method: method, path: url.path, query: url.query ?? "", contentType: contentType ?? "", body: body ?? Data()).json()
        let ad = associatedData(installID: installID, timestampMillis: timestampMillis, nonce: nonce)
        let message = signedMessage(method: method, path: url.path, timestampMillis: timestampMillis, nonce: nonce, inner: inner)
        let ciphertext = try sender.seal(frame(inner), authenticating: ad)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = ciphertext
        request.setValue(contentType_, forHTTPHeaderField: "Content-Type")
        request.setValue(contentType_, forHTTPHeaderField: "Accept")
        if let accessToken { request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization") }
        request.setValue(installID, forHTTPHeaderField: Header.install)
        request.setValue(String(timestampMillis), forHTTPHeaderField: Header.timestamp)
        request.setValue(base64URL(nonce), forHTTPHeaderField: Header.nonce)
        if let sign {
            let assertion = try await sign(message)
            if !assertion.isEmpty { request.setValue(base64URL(assertion), forHTTPHeaderField: Header.assertion) } // vide : installation de débogage
        }
        for (name, value) in outerHeaders { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue(key.kid, forHTTPHeaderField: Header.kid)
        request.setValue(base64URL(sender.encapsulatedKey), forHTTPHeaderField: Header.enc)
        return Sealed(request: request, responseKey: try sender.exportSecret(context: responseLabel, outputByteCount: 32),
                      associatedData: ad, signedMessage: message)
    }

    private static var contentType_: String { contentType }

    /// Réponse : en-tête `X-F1-Nonce` (12 octets, base64url) ; corps = AES-256-GCM `chiffré ‖ étiquette` sous la clé exportée,
    /// données associées = celles de la requête.
    static func open(_ body: Data, responseNonce: String?, with sealed: Sealed) throws -> Reply {
        guard let responseNonce, let nonceBytes = Data(base64URL: responseNonce), nonceBytes.count == 12, body.count >= 16 else {
            throw URLError(.cannotParseResponse)
        }
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonceBytes), ciphertext: body.dropLast(16), tag: body.suffix(16))
        let plain = try AES.GCM.open(box, using: sealed.responseKey, authenticating: sealed.associatedData)
        return try Reply.decode(unframe(plain))
    }
}

nonisolated extension Data {
    /// base64url sans remplissage (RFC 4648 §5).
    init?(base64URL text: String) {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        self.init(base64Encoded: base64)
    }
}
