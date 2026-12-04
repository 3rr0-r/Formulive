// CircuitLocations.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

struct CircuitCalibrationCollection: Decodable {
    let circuits: [CircuitCalibrationRecord]
}

struct CircuitCalibrationRecord: Decodable {
    struct Metadata: Decodable { let circuit: String; let year: Int; let event: String? }
    struct Source: Decodable { let session_key: Int; let circuit_key: Int?; let meeting_key: Int?; let location: String? }
    struct Transform: Decodable, Sendable {
        let matrix: [[Double]]
        let translation: [Double]
        var isUsable: Bool {
            guard matrix.count == 2, matrix.allSatisfy({ $0.count == 2 }), translation.count == 2,
                  (matrix.flatMap { $0 } + translation).allSatisfy({ $0.isFinite }) else { return false }
            return abs(matrix[0][0] * matrix[1][1] - matrix[0][1] * matrix[1][0]) > 1e-12
        }
    }
    struct Quality: Decodable { let sufficient_data: Bool?; let p95_distance_meters: Double? }
    let metadata: Metadata
    let year: Int
    let status: String
    let source: Source?
    let transform: Transform?
    let quality: Quality?
}

/// Bundle calibration records are decoded once, including year subfolders.
@MainActor
enum CircuitCalibrationLibrary {
    private static var cachedRecords: [CircuitCalibrationRecord]?
    static func invalidate() { cachedRecords = nil }

    private static func records() throws -> [CircuitCalibrationRecord] {
        if let cachedRecords { return cachedRecords }
        var urls: [URL] = []
        if let root = Bundle.main.url(forResource: "fia_calibration", withExtension: "json") {
            urls.append(root)
        }
        if let root = Bundle.main.resourceURL,
           let files = FileManager.default.enumerator(at: root,
                includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            for case let url as URL in files where url.lastPathComponent == "fia_calibration.json" {
                urls.append(url)
            }
        }
        let localURLs = CircuitFIAFiles.files(named: "fia_calibration.json")
        let uniqueURLs = Set(urls).sorted { $0.path < $1.path } + localURLs
        guard !uniqueURLs.isEmpty else {
            throw CircuitLocationError.message("fia_calibration.json is not yet available locally.")
        }
        var records: [CircuitCalibrationRecord] = []
        var errors: [String] = []
        for url in uniqueURLs {
            do {
                let collection = try CircuitPerformanceDiagnostics.decode(CircuitCalibrationCollection.self,
                    from: Data(contentsOf: url))
                if localURLs.contains(url) {
                    let years = Set(collection.circuits.map { $0.year })
                    records.removeAll { years.contains($0.year) }
                }
                records.append(contentsOf: collection.circuits)
            } catch {
                errors.append("\(url.lastPathComponent) : \(error.localizedDescription)")
            }
        }
        guard !records.isEmpty || errors.isEmpty else {
            throw CircuitLocationError.message("Unable to read calibrations: " + errors.joined(separator: "; "))
        }
        cachedRecords = records
        return records
    }

    /// Bridge FIA names to API identifiers using the calibrations already bundled.
    static func identity(for circuit: FIACircuit, year: Int) -> CircuitIdentityDescriptor {
        let metadata = circuit.metadata
        var result = CircuitIdentityDescriptor(
            names: [metadata.circuit, metadata.location, metadata.circuit_short_name].compactMap { $0 },
            events: metadata.year == year ? [metadata.event] : [],
            circuitKey: metadata.circuit_key,
            meetingKey: metadata.year == year ? metadata.meeting_key : nil, year: year)
        let query = CircuitIdentityDescriptor(names: [metadata.circuit],
                                              events: [metadata.event], year: metadata.year)
        let matches = ((try? records()) ?? []).filter { record in
            CircuitIdentityResolver.score(query, CircuitIdentityDescriptor(
                names: [record.metadata.circuit], events: [record.metadata.event].compactMap { $0 },
                year: record.year)) != nil
        }
        let keys = Set(matches.compactMap { $0.source?.circuit_key })
        if result.circuitKey == nil, keys.count == 1 { result.circuitKey = keys.first }
        let sameYear = matches.filter { $0.year == year }
        let meetingKeys = Set(sameYear.compactMap { $0.source?.meeting_key })
        if result.meetingKey == nil, meetingKeys.count == 1 { result.meetingKey = meetingKeys.first }
        result.names += matches.compactMap { $0.source?.location }
        return result
    }

    /// Calage d'une autre saison réutilisable comme repli : même règle que le serveur (`API.md`).
    static func previous(year: Int, circuitKey: Int?) throws -> CircuitCalibrationRecord? {
        guard let circuitKey else { return nil }
        return try records().filter { record in
            guard record.year == year, record.source?.circuit_key == circuitKey,
                  record.transform?.isUsable == true else { return false }
            if record.status == "validated" { return true }
            return (record.status == "sufficient_data" || record.quality?.sufficient_data == true)
                && (record.quality?.p95_distance_meters ?? .infinity) <= 8
        }.min { ($0.status == "validated" ? 0 : 1) < ($1.status == "validated" ? 0 : 1) }
    }

    static func nearest(circuit: FIACircuit, year: Int, circuitKey: Int?) throws -> CircuitCalibrationRecord {
        var query = identity(for: circuit, year: year)
        query.circuitKey = circuitKey ?? query.circuitKey
        let ranked = try records().compactMap { record -> (CircuitCalibrationRecord, Int)? in
            guard record.status == "validated", record.transform?.isUsable == true else { return nil }
            let descriptor = CircuitIdentityDescriptor(
                names: [record.metadata.circuit, record.source?.location].compactMap { $0 },
                events: [record.metadata.event].compactMap { $0 },
                circuitKey: record.source?.circuit_key, meetingKey: record.source?.meeting_key, year: record.year)
            return CircuitIdentityResolver.score(query, descriptor).map { (record, $0) }
        }
        guard let bestScore = ranked.map({ $0.1 }).max() else {
            throw CircuitLocationError.message("No compatible calibration for \(circuit.metadata.circuit).")
        }
        let strongest = ranked.filter { $0.1 == bestScore }.map { $0.0 }
        let physicalNames = Set(strongest.map { CircuitIdentityResolver.normalized($0.metadata.circuit) })
        let physicalKeys = Set(strongest.compactMap { $0.source?.circuit_key })
        guard physicalKeys.count <= 1, physicalNames.count <= 1 || physicalKeys.count == 1 else {
            throw CircuitLocationError.message("Multiple circuits match the requested calibration.")
        }
        return strongest.min { a, b in
            let ad = abs(a.year - year), bd = abs(b.year - year)
            return ad == bd ? a.year < b.year : ad < bd
        }!
    }

}

nonisolated struct CircuitLocationWire: Decodable, Sendable {
    let session_key: Int
    let driver_number: Int
    let date: String
    let x: Double?
    let y: Double?
}

struct CircuitLocationSample: Sendable {
    let time: TimeInterval
    let x: Double
    let y: Double
}

enum CircuitLocationError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

/// Network, JSON decoding and date parsing stay off the UI actor.
actor CircuitLocationService {
    private let network: URLSession
    private let fractional = ISO8601DateFormatter()

    init(network: URLSession) {
        self.network = network
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    private var sessionDrivers: [Int: [Int]] = [:]

    func fetch(session: Int, driver: Int?, after: Date, before: Date, transform: CircuitCalibrationRecord.Transform,
               baseURL: String) async throws -> [Int: [CircuitLocationSample]] {
        guard session > 0, before > after else { return [:] }
        if driver == nil {
            let batchURL = try CircuitLocalURL.make(base: baseURL, endpoint: "location_batch", filters: [
                URLQueryItem(name: "session_key", value: String(session)),
                URLQueryItem(name: "date>=", value: fractional.string(from: after)),
                URLQueryItem(name: "date<", value: fractional.string(from: before))])
            if let rows = try await CircuitLocalHTTP.shared.archiveLocationBatch(url: batchURL, network: network) {
                return try transformed(rows, session: session, driver: nil, after: after, before: before, transform: transform)
            }
            if sessionDrivers[session] == nil {
                let url = try CircuitLocalURL.make(base: baseURL, endpoint: "drivers",
                    filters: [URLQueryItem(name: "session_key", value: String(session))])
                let drivers = try await CircuitLocalHTTP.shared.decoded([CircuitReplayDriver].self,
                    url: url, network: network)
                let numbers = Array(Set(drivers.map(\.driver_number))).sorted()
                guard !numbers.isEmpty else {
                    throw CircuitLocationError.message("Driver list unavailable on the local server.")
                }
                sessionDrivers[session] = numbers
            }
            var result: [Int: [CircuitLocationSample]] = [:]
            for number in sessionDrivers[session] ?? [] {
                try Task.checkCancellation()
                let samples = try await fetch(session: session, driver: number, after: after, before: before,
                    transform: transform, baseURL: baseURL)
                for (key, value) in samples { result[key] = value }
            }
            return result
        }
        guard let driver else { throw URLError(.badURL) }
        let url = try CircuitLocalURL.make(base: baseURL, endpoint: "location", filters: [
            URLQueryItem(name: "session_key", value: String(session)),
            URLQueryItem(name: "driver_number", value: String(driver)),
            URLQueryItem(name: "date>=", value: fractional.string(from: after)),
            URLQueryItem(name: "date<", value: fractional.string(from: before))])
        let rows = try await CircuitLocalHTTP.shared.decoded([CircuitLocationWire].self,
            url: url, network: network)
        return try transformed(rows, session: session, driver: driver, after: after, before: before, transform: transform)
    }

    /// Lignes reçues par le flux en direct : mêmes validations que les fenêtres d'archives.
    func samples(_ rows: [CircuitLocationWire], session: Int,
                 transform: CircuitCalibrationRecord.Transform) throws -> [Int: [CircuitLocationSample]] {
        try transformed(rows, session: session, driver: nil, after: .distantPast, before: .distantFuture, transform: transform)
    }

    private func transformed(_ rows: [CircuitLocationWire], session: Int, driver: Int?,
        after: Date, before: Date, transform: CircuitCalibrationRecord.Transform) throws -> [Int: [CircuitLocationSample]] {
        var result: [Int: [CircuitLocationSample]] = [:]
        let m = transform.matrix
        let t = transform.translation
        for (index, row) in rows.enumerated() {
            if index % 4096 == 0 { try Task.checkCancellation() }
            guard row.session_key == session, (driver == nil || row.driver_number == driver),
                  let x = row.x, let y = row.y, x.isFinite, y.isFinite,
                  x != 0 || y != 0,
                  let date = AppISO8601.parse(row.date) else { continue }
            // Validate the response locally as well as in the URL.
            guard date >= after, date < before else { continue }
            let xx = m[0][0] * x + m[0][1] * y + t[0]
            let yy = m[1][0] * x + m[1][1] * y + t[1]
            guard xx.isFinite, yy.isFinite else { continue }
            result[row.driver_number, default: []].append(CircuitLocationSample(time: date.timeIntervalSince1970, x: xx, y: yy))
        }
        for number in Array(result.keys) {
            result[number]?.sort { $0.time < $1.time }
        }
        return result
    }
}

enum CircuitCarInterpolator {
    static func point(in values: [CircuitLocationSample], at time: TimeInterval) -> CGPoint? {
        guard let first = values.first, let last = values.last, time >= first.time, time <= last.time + 1 else { return nil }
        var lower = 0, upper = values.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if values[middle].time <= time { lower = middle + 1 } else { upper = middle }
        }
        guard lower > 0 else { return nil }
        let a = values[lower - 1]
        if lower == values.count { return CGPoint(x: a.x, y: a.y) }
        let b = values[lower]
        let gap = b.time - a.time
        // Hide missing telemetry instead of teleporting across a long gap.
        guard gap > 0, gap <= 2 else {
            return time - a.time <= 0.5 ? CGPoint(x: a.x, y: a.y) : nil
        }
        let f = min(max((time - a.time) / gap, 0), 1)
        return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
    }
}



// MARK: - SESSION SELECTOR MODELS
// ============================================================
