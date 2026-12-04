//
//  ServerRequestProtocol.swift
//  Formulive
//
//  Transport unique pour les requêtes vers le serveur Formulive (dispositions `.legacyPorts` et `.transition`) :
//  - en-tête X-Device-ID (UUID par installation, Keychain) pour la limite de débit par appareil ;
//  - jeton Bearer dans `.legacyPorts` seulement ;
//  - nouvel essai automatique sur 429 en respectant Retry-After (secondes ou date HTTP) ;
//  - le corps d'une requête est lu une fois : un POST renvoyé après un 429 repart avec son corps ;
//  - TLS : épinglage SPKI (ServerPinning.swift).
//  La disposition `.envelope` passe par ServerEnvelopeProtocol.
//

import Foundation

/// Une seule session pour tous les relais : les connexions TLS sont réutilisées. Chaque tâche est rattachée à son relais par son identifiant.
nonisolated final class ServerRelayHub: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = ServerRelayHub()
    private let lock = NSLock()
    private var relays: [Int: ServerRequestProtocol] = [:]
    private let trust = ServerTrustDelegate()
    private var urlSession: URLSession!
    var session: URLSession { urlSession }

    init(configuration: URLSessionConfiguration = ServerRelayHub.defaultConfiguration()) {
        super.init()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        urlSession = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    static func defaultConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        // Le relais transmet les octets au client, qui a son propre cache : aucun second cache ici.
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.tlsMinimumSupportedProtocolVersion = ServerEnvironment.current.layout == .legacyPorts ? .TLSv12 : .TLSv13
        return configuration
    }

    func start(_ request: URLRequest, for relay: ServerRequestProtocol) -> URLSessionDataTask {
        let task = session.dataTask(with: request)
        lock.withLock { relays[task.taskIdentifier] = relay }
        task.resume()
        return task
    }

    private func relay(for task: URLSessionTask) -> ServerRequestProtocol? {
        lock.withLock { relays[task.taskIdentifier] }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let relay = relay(for: dataTask) else { completionHandler(.cancel); return }
        relay.didReceive(response, from: dataTask, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        relay(for: dataTask)?.didLoad(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let relay = lock.withLock { relays.removeValue(forKey: task.taskIdentifier) }
        relay?.didComplete(task, error: error)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        trust.urlSession(session, didReceive: challenge, completionHandler: completionHandler)
    }

    func forget(_ task: URLSessionTask) {
        lock.withLock { _ = relays.removeValue(forKey: task.taskIdentifier) }
    }
}

/// Relais vers le serveur : ajoute X-Device-ID (et le jeton en `.legacyPorts`), réessaie sur 429.
/// La réponse est transmise au fur et à mesure (jamais mise en mémoire en entier) : un fichier de plusieurs centaines de Mo
/// (cartes des circuits) arrive en continu, au lieu de ne rien livrer jusqu'à la fin puis de dépasser le délai ou la mémoire.
nonisolated final class ServerRequestProtocol: URLProtocol, @unchecked Sendable {
    static let handledKey = "FormuliveServerHandled"
    static let maxRetries = 2
    /// Un corps plus gros qu'un petit JSON n'a rien à faire dans une requête de l'app.
    static let maxReplayBody = 8 * 1024 * 1024
    /// Remplacé par les tests ; nil = le hub partagé.
    static let hubOverride = Locked<ServerRelayHub?>(nil)
    static var hub: ServerRelayHub { hubOverride.value ?? .shared }

    private let lock = NSLock()
    private var serverTask: URLSessionDataTask?
    private var outgoing: URLRequest?
    private var attempt = 0
    private var stopped = false

    override class func canInit(with request: URLRequest) -> Bool {
        let environment = ServerEnvironment.current
        return environment.layout != .envelope
            && request.url?.host == environment.host
            && URLProtocol.property(forKey: handledKey, in: request) == nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let tagged = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        URLProtocol.setProperty(true, forKey: Self.handledKey, in: tagged)
        var request = tagged as URLRequest
        // Le flux du corps ne peut être lu qu'une fois : on le lit ici pour pouvoir renvoyer la requête après un 429.
        if request.httpBody == nil, let stream = request.httpBodyStream {
            guard let body = Self.drain(stream) else {
                client?.urlProtocol(self, didFailWithError: URLError(.dataLengthExceedsMaximum)); return
            }
            // Dans cet ordre : supprimer le flux efface aussi le corps déjà posé.
            request.httpBodyStream = nil
            request.httpBody = body
        }
        request.setValue(ServerIdentity.deviceID, forHTTPHeaderField: "X-Device-ID")
        if let token = ServerEnvironment.current.bearerToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        lock.withLock { outgoing = request }
        send()
    }

    private func send() {
        lock.withLock {
            guard !stopped, let outgoing else { return }
            serverTask = Self.hub.start(outgoing, for: self)
        }
    }

    override func stopLoading() {
        let task = lock.withLock { () -> URLSessionDataTask? in
            stopped = true
            defer { serverTask = nil }
            return serverTask
        }
        if let task { Self.hub.forget(task); task.cancel() }
    }

    /// Délai demandé par `Retry-After` (secondes entières ou date HTTP), borné à 1–5 s ; 1 s sans en-tête exploitable.
    static func retryDelay(header: String?, now: Date = Date()) -> TimeInterval {
        guard let text = header?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return 1 }
        let seconds: Double
        if let value = Double(text) { seconds = value }
        else if let date = try? Date(text, strategy: .http) { seconds = date.timeIntervalSince(now) }
        else { seconds = 1 }
        return min(max(seconds.isFinite ? seconds : 1, 1), 5)
    }

    static func drain(_ stream: InputStream) -> Data? {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        // Lecture bloquante jusqu'à la fin du flux : `hasBytesAvailable` est faux tant que URLSession n'a pas alimenté le flux
        // (le corps d'un POST arrivait alors vide).
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { return nil }
            if count == 0 { break }
            data.append(buffer, count: count)
            if data.count > maxReplayBody { return nil }
        }
        return data
    }

    fileprivate func didReceive(_ response: URLResponse, from dataTask: URLSessionDataTask,
                                completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        if let http, http.statusCode == 429 {
            let canRetry = lock.withLock { () -> Bool in
                guard attempt < Self.maxRetries, !stopped else { return false }
                attempt += 1
                return true
            }
            if canRetry {
                let wait = Self.retryDelay(header: http.value(forHTTPHeaderField: "Retry-After"))
                Self.hub.forget(dataTask) // sa fin (annulée) ne doit rien signaler
                completionHandler(.cancel)
                DispatchQueue.global().asyncAfter(deadline: .now() + wait) { [self] in send() }
                return
            }
        }
        if let http, http.statusCode >= 400 { appReportError("HTTP \(http.statusCode) \(dataTask.originalRequest?.url?.path ?? "?")") }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        completionHandler(.allow)
    }

    fileprivate func didLoad(_ data: Data) {
        client?.urlProtocol(self, didLoad: data)
    }

    fileprivate func didComplete(_ task: URLSessionTask, error: Error?) {
        if let error {
            if (error as? URLError)?.code != .cancelled {
                appReportError("\(task.originalRequest?.url?.path ?? "?") : \((error as? URLError)?.localizedDescription ?? "erreur")")
            }
            client?.urlProtocol(self, didFailWithError: error)
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

nonisolated extension URLSessionConfiguration {
    /// `.ephemeral` + transport serveur (à utiliser pour tout appel vers `AppServerConfig.host`).
    static var serverEphemeral: URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ServerRequestProtocol.self, ServerEnvelopeProtocol.self] + (config.protocolClasses ?? [])
        return config
    }
}
