//
//  ServerEnvelopeProtocol.swift
//  Formulive
//
//  Disposition `.envelope` : chaque requête vers le serveur part scellée dans `POST /v1/e` (ServerEnvelope.swift)
//  et la réponse est déchiffrée avant d'être rendue au client comme une réponse HTTP ordinaire.
//  Chaque nouvel essai est scellé à nouveau : le serveur refuse un nonce déjà vu.
//  Les fichiers de plusieurs centaines de Mo sortent de l'enveloppe : un jeton signé est demandé dans l'enveloppe
//  (`POST /v1/files/issue`), puis le fichier arrive par `GET /files/<jeton>` (intégrité seule, API.md « Large files »).
//

import Foundation

nonisolated final class ServerEnvelopeProtocol: URLProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var worker: Task<Void, Never>?

    override class func canInit(with request: URLRequest) -> Bool {
        let environment = ServerEnvironment.current
        return environment.layout == .envelope && request.url?.host == environment.host
            && !ServerEnvelope.plainPaths.contains(request.url?.path ?? "")
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let original = request
        let started = Task { [self] in
            do { try await run(original) }
            catch is CancellationError {}
            catch { if !Task.isCancelled { client?.urlProtocol(self, didFailWithError: error) } }
        }
        lock.withLock { worker = started }
    }

    override func stopLoading() {
        lock.withLock { worker?.cancel(); worker = nil }
    }

    private func run(_ original: URLRequest) async throws {
        guard let url = original.url else { throw URLError(.badURL) }
        let method = original.httpMethod ?? "GET"
        let body: Data?
        if let inline = original.httpBody { body = inline }
        else if let stream = original.httpBodyStream {
            guard let drained = ServerRequestProtocol.drain(stream) else { throw URLError(.dataLengthExceedsMaximum) }
            body = drained
        } else { body = nil }
        let fields = original.allHTTPHeaderFields ?? [:]
        var headers: [String: String] = [:]
        for name in ["Content-Type", ServerEnvelope.debugHeader] {
            if let value = fields.first(where: { $0.key.lowercased() == name.lowercased() })?.value { headers[name] = value }
        }

        if ServerEnvelope.largeFilePrefixes.contains(where: { url.path.hasPrefix($0) }) {
            // Beaucoup de ces fichiers tiennent dans l'enveloppe (calibration : quelques Ko) : on essaie d'abord, le jeton `/files` ne sert qu'au refus 413.
            let isRange = fields.keys.contains { ["range", "if-range"].contains($0.lowercased()) }
            // L'archive .f1maps (300 Mo+) ne tient jamais dans l'enveloppe : jeton direct.
            if !isRange, !url.path.hasSuffix(".f1maps"), !url.path.hasPrefix("/v1/fia/map/") {
                // Coupure en cours de réponse (réseau instable) : on passe au jeton direct, téléchargé par tranches reprises.
                if case let (first, firstData)? = try? await exchange(method: method, url: url, headers: headers, body: body, timeout: original.timeoutInterval),
                   first.statusCode != 413 { deliver(first, firstData); return }
                try Task.checkCancellation()
            }
            try await runLargeFile(original, url: url, headers: fields)
            return
        }
        let (response, data) = try await exchange(method: method, url: url, headers: headers, body: body, timeout: original.timeoutInterval)
        deliver(response, data)
    }

    /// Un échange scellé : la réponse du service (statut réel compris) ou, en cas d'échec de transport, la réponse externe telle quelle.
    private func exchange(method: String, url: URL, headers: [String: String], body: Data?, timeout: TimeInterval) async throws -> (HTTPURLResponse, Data) {
        let environment = ServerEnvironment.current
        guard let key = environment.envelopeKeys.first else { throw URLError(.serverCertificateUntrusted) } // aucune clé publiée
        var signer = environment.signer
        // Au démarrage, des écrans partent avant la fin de l'enregistrement de l'installation : on attend un peu au lieu d'échouer.
        // shortcut: attente par sondage (10 s au plus) ; un signal d'« installation prête » serait plus propre.
        var waited = 0
        while signer == nil, !ServerEnvelope.anonymousPaths.contains(url.path), waited < 40 {
            try await Task.sleep(for: .milliseconds(250)); waited += 1
            signer = ServerEnvironment.current.signer
        }
        guard signer != nil || ServerEnvelope.anonymousPaths.contains(url.path) else {
            throw URLError(.userAuthenticationRequired) // installation non enregistrée
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
        components.path = ServerEnvelope.path
        components.query = nil
        guard let endpoint = components.url else { throw URLError(.badURL) }

        var attempt = 0
        var refreshed = false
        while true {
            try Task.checkCancellation()
            let timestamp = ServerEnvelope.nowMillis()
            let nonce = ServerEnvelope.randomNonce()
            let anonymous = ServerEnvelope.anonymousPaths.contains(url.path)
            var token: String?
            if let signer, !anonymous, url.path != ServerEnvelope.refreshPath { token = try await signer.accessToken(refresh: false) }
            let outerHeaders = headers.filter { $0.key == ServerEnvelope.debugHeader }
            let sealed = try await ServerEnvelope.seal(
                method: method, url: url, contentType: headers["Content-Type"], body: body, key: key,
                installID: signer?.installID ?? "", accessToken: token, outerHeaders: outerHeaders, timestampMillis: timestamp, nonce: nonce,
                sign: anonymous ? nil : signer.map { signer in { message in try await signer.sign(message) } }, endpoint: endpoint)
            var outer = sealed.request
            outer.timeoutInterval = timeout
            let (data, response) = try await ServerRequestProtocol.hub.session.data(for: outer)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }

            switch http.statusCode {
            case 200:
                guard data.count <= ServerEnvelope.maxReplyBytes + 4096 else { throw URLError(.dataLengthExceedsMaximum) }
                let reply = try ServerEnvelope.open(data, responseNonce: http.value(forHTTPHeaderField: ServerEnvelope.Header.nonce), with: sealed)
                guard let inner = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers) else {
                    throw URLError(.cannotParseResponse)
                }
                if reply.status >= 400 { appReportError("HTTP \(reply.status) \(url.path)") }
                return (inner, reply.body)
            case 408 where attempt < 1 && ServerEnvelope.adjustClock(from: http):
                attempt += 1 // écart d'horloge : on recale sur l'heure du serveur et on rescelle, une seule fois
            case 401 where !refreshed && signer != nil && ServerEnvelope.isTokenExpired(data):
                refreshed = true // jeton d'accès périmé : renouvelé, puis la requête repart une fois
                _ = try await signer?.accessToken(refresh: true)
            case 429 where attempt < ServerRequestProtocol.maxRetries:
                attempt += 1
                try await Task.sleep(for: .seconds(ServerRequestProtocol.retryDelay(header: http.value(forHTTPHeaderField: "Retry-After"))))
            default:
                // Échec de transport (400, 401, 413, 426 …) : aucun contenu chiffré, le statut externe est le vrai.
                appReportError("HTTP \(http.statusCode) enveloppe \(url.path)")
                return (http, data)
            }
        }
    }

    private static let chunkSize = 1 << 20   // petites tranches : une coupure ne coûte qu'1 Mo

    private struct FileTicket: Decodable {
        let url: String
        let sha256: String?
        let size: Int?
    }

    /// Jeton signé dans l'enveloppe, puis le fichier en direct : le client en vérifie lui-même le `sha256` (index `/v1/fia/maps`).
    private func runLargeFile(_ original: URLRequest, url: URL, headers: [String: String]) async throws {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
        components.path = ServerEnvelope.filesIssuePath
        components.query = nil
        guard let issueURL = components.url else { throw URLError(.badURL) }
        let request = try JSONEncoder().encode(["path": url.path])
        let (issued, data) = try await exchange(method: "POST", url: issueURL, headers: ["Content-Type": "application/json"],
                                                body: request, timeout: original.timeoutInterval)
        guard issued.statusCode == 200, let ticket = try? JSONDecoder().decode(FileTicket.self, from: data),
              ticket.url.hasPrefix("/files/"), let direct = URL(string: ServerEnvironment.current.filesBase + ticket.url) else {
            deliver(issued, data) // refus du serveur (404, 423 …) : le client le voit tel quel
            return
        }
        let wantsRange = headers.keys.contains { $0.lowercased() == "range" }
        if !wantsRange, let total = ticket.size, total > Self.chunkSize {
            // Le délai de la requête externe court tant qu'aucun octet n'arrive : on transmet par tranches de 4 Mo, jamais le fichier entier d'un coup.
            var fields = ["Content-Type": "application/octet-stream", "Content-Length": String(total)]
            if let sha = ticket.sha256 { fields["ETag"] = "\"\(sha)\"" }
            guard let head = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: fields) else { throw URLError(.cannotParseResponse) }
            client?.urlProtocol(self, didReceive: head, cacheStoragePolicy: .notAllowed)
            var offset = 0
            defer { Task { @MainActor in CircuitDownloadProgress.shared.finish() } }
            while offset < total {
                try Task.checkCancellation()
                let end = min(offset + Self.chunkSize, total) - 1
                var part = URLRequest(url: direct)
                part.timeoutInterval = 30
                part.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
                var chunk: Data?
                var failure = ""
                for attempt in 0..<6 where chunk == nil {
                    do {
                        let (bytes, reply) = try await ServerRequestProtocol.hub.session.data(for: part)
                        let status = (reply as? HTTPURLResponse)?.statusCode ?? 0
                        if status == 206, bytes.count == end - offset + 1 { chunk = bytes }
                        else { failure = "HTTP \(status), \(bytes.count) octets" }
                    } catch { failure = "NSURLError \((error as NSError).code)" }
                    if chunk == nil, attempt < 5 { try await Task.sleep(for: .seconds(min(8, 1 << attempt))) }
                }
                guard let chunk else {
                    try Task.checkCancellation()
                    // Jamais l'URL : son chemin porte le jeton signé.
                    appReportError("Tranche \(offset)/\(total) \(direct.host ?? "") : \(failure)")
                    throw URLError(.networkConnectionLost)
                }
                client?.urlProtocol(self, didLoad: chunk)
                offset = end + 1
                await CircuitDownloadProgress.shared.set(done: offset, total: total)
            }
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var download = URLRequest(url: direct)
        download.timeoutInterval = original.timeoutInterval
        for name in ["Range", "If-Range"] {
            if let value = headers.first(where: { $0.key.lowercased() == name.lowercased() })?.value { download.setValue(value, forHTTPHeaderField: name) }
        }
        let (file, response) = try await ServerRequestProtocol.hub.session.download(for: download)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var fields: [String: String] = [:]
        for name in ["Content-Type", "Content-Length", "Content-Range", "Accept-Ranges"] {
            if let value = http.value(forHTTPHeaderField: name) { fields[name] = value }
        }
        if let sha = ticket.sha256 { fields["ETag"] = "\"\(sha)\"" }
        guard let forwarded = HTTPURLResponse(url: url, statusCode: http.statusCode, httpVersion: "HTTP/1.1", headerFields: fields) else {
            throw URLError(.cannotParseResponse)
        }
        client?.urlProtocol(self, didReceive: forwarded, cacheStoragePolicy: .notAllowed)
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        while let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            client?.urlProtocol(self, didLoad: chunk)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    private func deliver(_ response: HTTPURLResponse, _ body: Data) {
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}
