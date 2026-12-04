import Foundation
import simd
import CryptoKit

// A server transform is scoped to BOTH a timing session and the exact FIA
// coordinates used by this prototype. Annual calibrations are not interchangeable.
actor PrototypeSessionCalibration {
    static let shared = PrototypeSessionCalibration()
    private struct Stored: Codable {
        let key: String
        let matrix: [[Double]]
        let translation: [Double]
        let rmsMeters: Double
        let validationP95Meters: Double
    }
    private var cache: [String: Stored] = [:]

    func resolve(session: CircuitSessionOption, target: [SIMD2<Double>],trackLengthMeters: Double,
                 network: URLSession, service: CircuitLocationService,
                 onProvisional: @Sendable (CircuitCalibrationRecord.Transform) -> Void = { _ in }) async throws -> CircuitCalibrationRecord.Transform {
        let source = await CircuitLocalHTTP.shared.calibrationSourceIdentity(network: network)
        let identity: [String: Any] = ["version": 2,"trackLengthMeters": trackLengthMeters,"session": session.id,
            "archives": AppServerConfig.archivesBaseURL,
            "source": source,"target": target.map { [$0.x,$0.y] }]
        let bytes = try JSONSerialization.data(withJSONObject: identity,options: [.sortedKeys])
        let key = SHA256.hash(data: bytes).map { String(format: "%02x",$0) }.joined()
        let folder = FileManager.default.urls(for: .applicationSupportDirectory,in: .userDomainMask)[0]
            .appendingPathComponent("PrototypeSessionCalibration",isDirectory: true)
        let path=folder.appendingPathComponent(key+".json")
        if cache[key] == nil, let data=try? Data(contentsOf: path),
           let stored=try? JSONDecoder().decode(Stored.self,from: data),stored.key==key {
            cache[key]=stored
        }
        if let stored=cache[key] {
            let transform=CircuitCalibrationRecord.Transform(matrix: stored.matrix,translation: stored.translation)
            if transform.isUsable {
                #if DEBUG
                print("Prototype calibration: exact session cache session=\(session.id) geometry=\(key.prefix(12))")
                #endif
                return transform
            }
        }
        do {
                if let remote=try await serverCalibration(session: session.id,target: target,key: key,source: source,trackLengthMeters: trackLengthMeters,network: network, onProvisional: onProvisional) {
                    try Task.checkCancellation()
                    guard await CircuitLocalHTTP.shared.calibrationSourceIdentity(network: network)==source,
                          !(await CircuitLocalHTTP.shared.needsSourceRestart(network: network)) else {
                        throw CircuitSourceRoutingError.sourceChanged
                    }
                    let stored=Stored(key: key,matrix: remote.matrix,translation: remote.translation,
                                      rmsMeters: remote.rms_meters,validationP95Meters: remote.validation_p95_meters)
                    try FileManager.default.createDirectory(at: folder,withIntermediateDirectories: true)
                    try JSONEncoder().encode(stored).write(to: path,options: .atomic)
                    cache[key]=stored
                    #if DEBUG
                    print("Prototype calibration: HTTP server ready session=\(session.id)")
                    #endif
                    return CircuitCalibrationRecord.Transform(matrix: stored.matrix,translation: stored.translation)
                }
            } catch {
                try Task.checkCancellation()
                let currentSource=await CircuitLocalHTTP.shared.calibrationSourceIdentity(network: network)
                let restart=await CircuitLocalHTTP.shared.needsSourceRestart(network: network)
                if currentSource != source || restart { throw CircuitSourceRoutingError.sourceChanged }
                throw error
        }
        throw CircuitLocationError.message("Calibration serveur indisponible. Vérifier le service sur le port 8004.")
    }

    private struct RemoteReply: Decodable {
        let status: String
        let request_key: String?
        let job_id: String?
        let result: RemoteResult?
        let provisional: CircuitCalibrationRecord.Transform?
        let error: String?
    }
    private struct RemoteResult: Decodable {
        let session_key: Int
        let source: String
        let matrix: [[Double]]
        let translation: [Double]
        let rms_meters: Double
        let validation_p95_meters: Double
    }
    private func serverCalibration(session: Int,target: [SIMD2<Double>],key: String,
                                   source: String,trackLengthMeters: Double,network: URLSession,
                                   onProvisional: @Sendable (CircuitCalibrationRecord.Transform) -> Void) async throws -> RemoteResult? {
        let base=AppServerConfig.dataServerBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url=URL(string: base+"/v1/calibration") else { return nil }
        var length=0.0
        for i in target.indices { length += simd_length(target[(i+1)%target.count]-target[i]) }
        guard length>1 else { return nil }
        let payload: [String: Any] = ["session_key": session,"source": source,"request_key": key,
                                     "target": target.map { [$0.x,$0.y] },"meters_per_unit": trackLengthMeters/length]
        let body=try JSONSerialization.data(withJSONObject: payload)
        var job: String?
        var didSendProvisional = false
        var attempt = 0
        while attempt < 90 || didSendProvisional {
            defer { attempt += 1 }
            try Task.checkCancellation()
            var request=URLRequest(url: url)
            if let job,let statusURL=URL(string: base+"/v1/jobs/"+job+"?request_key="+key) {
                request=URLRequest(url: statusURL)
            } else {
                request.httpMethod="POST";request.httpBody=body
                request.setValue("application/json",forHTTPHeaderField: "Content-Type")
            }
            request.timeoutInterval=attempt==0 ? 2 : 10
            let (data,response)=try await network.data(for: request)
            guard let http=response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode==200 {
                let reply=try JSONDecoder().decode(RemoteReply.self,from: data)
                guard reply.status=="ready",reply.request_key==key,let value=reply.result,
                      value.session_key==session,value.source==source,
                      value.rms_meters.isFinite,value.rms_meters<=5,
                      value.validation_p95_meters.isFinite,value.validation_p95_meters<=10,
                      CircuitCalibrationRecord.Transform(matrix: value.matrix,translation: value.translation).isUsable else {
                    throw URLError(.cannotDecodeContentData)
                }
                return value
            }
            if http.statusCode != 202 {
                // Preserve the calibration server's reason instead of reducing
                // every failure (404, 409, 422, 500…) to the same opaque -1011.
                let reply = try? JSONDecoder().decode(RemoteReply.self, from: data)
                let reason = reply?.error?.trimmingCharacters(in: .whitespacesAndNewlines)
                let detail = reason.flatMap { $0.isEmpty ? nil : String($0.prefix(400)) }
                    ?? "Le serveur de calibration n'a pas fourni de motif."
                #if DEBUG
                print("[CircuitCalibrationFailure] session=\(session) HTTP=\(http.statusCode) phase=\(job == nil ? "submit" : "poll") reason=\(detail) body=\(String(decoding: data.prefix(300), as: UTF8.self))")
                try? "session=\(session) HTTP=\(http.statusCode) url=\(http.url?.absoluteString ?? "") body=\(String(decoding: data.prefix(400), as: UTF8.self))\n".write(toFile: "/tmp/formulive_calibration_failure.txt", atomically: true, encoding: .utf8)
                #endif
                throw CircuitLocationError.message(
                    "Calibration session \(session) — HTTP \(http.statusCode) : \(detail)")
            }
            let pending=try JSONDecoder().decode(RemoteReply.self,from: data)
            guard pending.request_key==key,let identifier=pending.job_id,identifier.count==64,
                  identifier.allSatisfy({ "0123456789abcdef".contains($0) }) else {
                throw URLError(.cannotDecodeContentData)
            }
            if !didSendProvisional, let provisional = pending.provisional, provisional.isUsable {
                guard await CircuitLocalHTTP.shared.calibrationSourceIdentity(network: network) == source,
                      !(await CircuitLocalHTTP.shared.needsSourceRestart(network: network)) else {
                    throw CircuitSourceRoutingError.sourceChanged
                }
                didSendProvisional = true
                onProvisional(provisional)
            }
            // Insufficient driving data can become available later in FP1.
            // Resubmit after the server's retry window, using the same job key.
            if pending.status == "waiting" {
                job = nil
                try await Task.sleep(for: .seconds(30))
            } else {
                job = identifier
                try await Task.sleep(for: .milliseconds(800))
            }
        }
        throw URLError(.timedOut)
    }

}

