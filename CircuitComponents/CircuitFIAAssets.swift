// CircuitFIAAssets.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

nonisolated enum CircuitFIAFiles {
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FIAResources", isDirectory: true)
    }
    static func file(year: Int, name: String) -> URL {
        root.appendingPathComponent(String(year), isDirectory: true).appendingPathComponent(name)
    }
    static func files(named name: String) -> [URL] {
        let years = (try? FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: nil)) ?? []
        return years.filter { Int($0.lastPathComponent) != nil }.map { $0.appendingPathComponent(name) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }.sorted { $0.path < $1.path }
    }
    static func mapFiles() -> [URL] {
        let years = (try? FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: nil)) ?? []
        return years.compactMap { folder in
            guard let year = Int(folder.lastPathComponent) else { return nil }
            let url = file(year: year, name: "CircuitMaps_\(year).f1maps")
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }
}

nonisolated struct CircuitFIAResource: Codable, Sendable {
    let name: String
    let year: Int
    let updated_at: String
    let size: Int
    let sha256: String
}
nonisolated struct CircuitMapEntryMeta: Codable, Sendable {
    let file: String
    let circuit: String
    let event: String
    let sha256: String
}
nonisolated struct CircuitFIAManifest: Decodable, Sendable {
    let schema_version: Int
    let year: Int
    let resources: [CircuitFIAResource]
}
actor CircuitFIASync {
    static let shared = CircuitFIASync()
    private var lastCheck: [String: Date] = [:]
    private var running: [String: Task<Bool, Never>] = [:]

    func cancelDownloads() {
        for task in running.values { task.cancel() }
        running.removeAll(); lastCheck.removeAll()
    }

    func synchronize(year: Int, base: String, includeMaps: Bool = true) async -> Bool {
        if PrototypeArchiveMode.enabled { return false }
        let key = "\(base)|\(year)|\(includeMaps)"
        if let task = running[key] { return await task.value }
        if let date = lastCheck[key], Date().timeIntervalSince(date) < 60 { return false }
        let task = Task { await self.fetch(year: year, base: base, includeMaps: includeMaps) }
        running[key] = task
        let changed = await task.value
        if !task.isCancelled {
            running[key] = nil
            lastCheck[key] = Date()
        }
        return changed
    }

    private func fetch(year: Int, base: String, includeMaps: Bool) async -> Bool {
        let commitToken = AppDownloadCommit.shared.token
        var changed = false
        let configuration = URLSessionConfiguration.serverEphemeral
        configuration.timeoutIntervalForRequest = 8
        // Les cartes des circuits dépassent 300 Mo : 180 s ne suffisent pas sur un réseau moyen.
        configuration.timeoutIntervalForResource = 1800
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        do {
            let resourceBase = AppServerConfig.withV1(base)
            let url = try CircuitLocalURL.make(base: resourceBase, endpoint: "fia/resources",
                filters: [URLQueryItem(name: "year", value: String(year))])
            let (data, response) = try await CircuitTransfer.data(for: URLRequest(url: url), network: session)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let manifest = try CircuitPerformanceDiagnostics.decode(CircuitFIAManifest.self, from: data)
            guard manifest.schema_version == 1, manifest.year == year else { throw URLError(.cannotParseResponse) }
            let allowed = Set(["fia_circuits.json", "fia_calibration.json", "CircuitMaps_\(year).f1maps"])
            // L'archive entière (300 Mo+) n'est plus téléchargée : chaque fond arrive seul, à la demande (`synchronizeMap`).
            // Les circuits arrivent un par un (`circuitsData`) : le fichier annuel de 10 Mo n'est plus téléchargé.
            for resource in manifest.resources where !resource.name.hasSuffix(".f1maps") && resource.name != "fia_circuits.json" {
                do {
                    guard resource.year == year, allowed.contains(resource.name), resource.size > 0,
                          resource.sha256.count == 64 else { throw URLError(.cannotParseResponse) }
                    try Task.checkCancellation()
                    let target = CircuitFIAFiles.file(year: year, name: resource.name)
                    let versionURL = target.appendingPathExtension("version.json")
                    let previous = (try? Data(contentsOf: versionURL)).flatMap {
                        try? CircuitPerformanceDiagnostics.decode(CircuitFIAResource.self, from: $0)
                    }
                    // Server date is persisted separately from iPhone filesystem dates.
                    // Same size and stored hash: trust it, no re-hash of a 300 MB file at every check.
                    let cachedSize = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int) ?? -1
                    if let previous, previous.sha256 == resource.sha256, cachedSize == resource.size {
                        if previous.updated_at != resource.updated_at {
                            try AppDownloadCommit.shared.write(token: commitToken) {
                                try JSONEncoder().encode(resource).write(to: versionURL, options: .atomic)
                            }
                        }
                        continue
                    }
                    try Self.requireFreeSpace(resource.size)
                    let downloadURL = try CircuitLocalURL.make(base: resourceBase,
                        endpoint: "fia/resource/\(year)/\(resource.name)", filters: [])
                    let (temporary, response) = try await CircuitTransfer.download(for: URLRequest(url: downloadURL), network: session)
                    defer { try? FileManager.default.removeItem(at: temporary) }
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                    let bytes = try Data(contentsOf: temporary, options: .mappedIfSafe) // mapped: not loaded in RAM
                    let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                    guard bytes.count == resource.size, hash == resource.sha256 else { throw URLError(.cannotDecodeContentData) }
                    try await validate(bytes, name: resource.name, year: year)
                    try Task.checkCancellation()
                    try AppDownloadCommit.shared.write(token: commitToken) {
                        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        // Rename, not copy: no second 300 MB write.
                        if FileManager.default.fileExists(atPath: target.path) {
                            _ = try FileManager.default.replaceItemAt(target, withItemAt: temporary)
                        } else {
                            try FileManager.default.moveItem(at: temporary, to: target)
                        }
                        try JSONEncoder().encode(resource).write(to: versionURL, options: .atomic)
                    }
                    changed = true
                    #if DEBUG
                    print("Circuit FIA updated: \(year)/\(resource.name), \(resource.updated_at)")
                    #endif
                } catch is CancellationError { return changed } catch {
                    appReportError("FIA \(resource.name) : \(error.localizedDescription)")
                    #if DEBUG
                    print("Circuit FIA resource \(resource.name): \(error.localizedDescription)")
                    #endif
                }
            }
        } catch {
            appReportError("FIA manifest : \(error.localizedDescription)")
            #if DEBUG
            print("Circuit FIA version check: \(error.localizedDescription)")
            #endif
        }
        return changed
    }

    /// Fond 2D d'un seul circuit : index `fia/maps?year=`, puis `fia/map/<year>/<id>` (octets exacts de l'entrée), vérifié par sha256.
    /// Retourne vrai si un fichier a été écrit.
    func synchronizeMap(year: Int, circuit: String, event: String, base: String) async -> Bool {
        if PrototypeArchiveMode.enabled { return false }
        let key = "map|\(base)|\(year)|\(circuit)|\(event)"
        if let task = running[key] { return await task.value }
        let task = Task { await self.fetchMap(year: year, circuit: circuit, event: event, base: base) }
        running[key] = task
        let changed = await task.value
        if !task.isCancelled { running[key] = nil }
        return changed
    }

    private struct MapIndex: Decodable {
        struct Entry: Decodable { let id: String; let circuit: String; let event: String; let length: Int; let sha256: String }
        let entries: [Entry]
    }

    private func fetchMap(year: Int, circuit: String, event: String, base: String) async -> Bool {
        let commitToken = AppDownloadCommit.shared.token
        let configuration = URLSessionConfiguration.serverEphemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 600
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        do {
            let resourceBase = AppServerConfig.withV1(base)
            let indexURL = try CircuitLocalURL.make(base: resourceBase, endpoint: "fia/maps",
                filters: [URLQueryItem(name: "year", value: String(year))])
            let (data, response) = try await CircuitTransfer.data(for: URLRequest(url: indexURL), network: session)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let index = try CircuitPerformanceDiagnostics.decode(MapIndex.self, from: data)
            let matches = index.entries.filter { $0.circuit == circuit && $0.event == event }
            guard matches.count == 1, let entry = matches.first, entry.length > 0, entry.sha256.count == 64,
                  entry.id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { throw URLError(.cannotParseResponse) }
            let folder = CircuitFIAFiles.file(year: year, name: "maps")
            let target = folder.appendingPathComponent("\(entry.id).\(entry.sha256.prefix(16)).json")
            let metaURL = folder.appendingPathComponent("\(entry.id).meta.json")
            if FileManager.default.fileExists(atPath: target.path) { return false }
            try Self.requireFreeSpace(entry.length)
            let downloadURL = try CircuitLocalURL.make(base: resourceBase, endpoint: "fia/map/\(year)/\(entry.id)", filters: [])
            let (temporary, reply) = try await CircuitTransfer.download(for: URLRequest(url: downloadURL), network: session)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard (reply as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let bytes = try Data(contentsOf: temporary, options: .mappedIfSafe)
            let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            guard bytes.count == entry.length, hash == entry.sha256 else { throw URLError(.cannotDecodeContentData) }
            _ = try CircuitPerformanceDiagnostics.decode(CircuitMapArchivePayload.self, from: bytes)
            try Task.checkCancellation()
            try AppDownloadCommit.shared.write(token: commitToken) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                if let old = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                    for url in old where url.lastPathComponent.hasPrefix(entry.id + ".") && url != target { try? FileManager.default.removeItem(at: url) }
                }
                try FileManager.default.moveItem(at: temporary, to: target)
                let meta = CircuitMapEntryMeta(file: target.lastPathComponent, circuit: circuit, event: event, sha256: entry.sha256)
                try JSONEncoder().encode(meta).write(to: metaURL, options: .atomic)
            }
            return true
        } catch {
            appReportError("Fond 2D \(circuit) : \(error.localizedDescription)")
            #if DEBUG
            print("Circuit map entry \(circuit): \(error.localizedDescription)")
            #endif
            return false
        }
    }

    private struct CircuitIndex: Decodable {
        struct Entry: Decodable { let id: String; let length: Int; let sha256: String }
        let entries: [Entry]
    }

    /// Circuits d'une saison, un par un : index `fia/circuits?year=`, puis `fia/circuit/<year>/<id>` seulement pour ceux dont le sha256 a changé.
    /// Rend `{"circuits":[…]}` assemblé à partir des octets exacts de chaque entrée (`circuits/<id>.<sha16>.json` en cache).
    func circuitsData(year: Int, base: String) async throws -> Data {
        let resourceBase = AppServerConfig.withV1(base)
        let indexURL = try CircuitLocalURL.make(base: resourceBase, endpoint: "fia/circuits",
            filters: [URLQueryItem(name: "year", value: String(year))])
        let (data, response) = try await CircuitTransfer.data(for: URLRequest(url: indexURL), network: URLSession.shared)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let index = try CircuitPerformanceDiagnostics.decode(CircuitIndex.self, from: data)
        let folder = CircuitFIAFiles.file(year: year, name: "circuits")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var parts: [Data] = []
        for entry in index.entries {
            guard entry.length > 0, entry.sha256.count == 64,
                  entry.id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { throw URLError(.cannotParseResponse) }
            try Task.checkCancellation()
            let target = folder.appendingPathComponent("\(entry.id).\(entry.sha256.prefix(16)).json")
            if let cached = try? Data(contentsOf: target), cached.count == entry.length { parts.append(cached); continue }
            let url = try CircuitLocalURL.make(base: resourceBase, endpoint: "fia/circuit/\(year)/\(entry.id)", filters: [])
            let (bytes, reply) = try await CircuitTransfer.data(for: URLRequest(url: url), network: URLSession.shared)
            let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            guard (reply as? HTTPURLResponse)?.statusCode == 200, bytes.count == entry.length, hash == entry.sha256 else {
                throw URLError(.cannotDecodeContentData)
            }
            if let old = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                for file in old where file.lastPathComponent.hasPrefix(entry.id + ".") { try? FileManager.default.removeItem(at: file) }
            }
            try bytes.write(to: target, options: .atomic)
            parts.append(bytes)
        }
        guard !parts.isEmpty else { throw URLError(.cannotParseResponse) }
        var assembled = Data("{\"circuits\":[".utf8)
        for (position, part) in parts.enumerated() {
            if position > 0 { assembled.append(UInt8(ascii: ",")) }
            assembled.append(part)
        }
        assembled.append(contentsOf: "]}".utf8)
        return assembled
    }

    /// Refuse the download when the disk cannot hold the file (plus 10 %), instead of failing half way.
    private static func requireFreeSpace(_ size: Int) throws {
        let values = try? CircuitFIAFiles.root.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = values?.volumeAvailableCapacityForImportantUsage, free < Int64(size) + Int64(size) / 10 {
            throw URLError(.cannotWriteToFile)
        }
    }

    private func validate(_ data: Data, name: String, year: Int) async throws {
        if name.hasSuffix(".json") {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let circuits = object["circuits"] as? [[String: Any]],
                  name != "fia_circuits.json" || !circuits.isEmpty else { throw URLError(.cannotParseResponse) }
            for circuit in circuits {
                guard let metadata = circuit["metadata"] as? [String: Any],
                      metadata["year"] as? Int == year else { throw URLError(.cannotParseResponse) }
            }
            // Check the exact app models before replacing a usable local JSON.
            try await MainActor.run {
                if name == "fia_circuits.json" {
                    let collection = try CircuitPerformanceDiagnostics.decode(FIACircuitCollection.self, from: data)
                    guard collection.circuits.allSatisfy({ !BSplineEvaluator.sample(spline: $0.track.spline, samples: 16).isEmpty })
                    else { throw CircuitError.invalidSpline }
                } else {
                    _ = try CircuitPerformanceDiagnostics.decode(CircuitCalibrationCollection.self, from: data)
                }
            }
        } else {
            guard data.count >= 16, Array(data.prefix(8)) == Array("F1MAPS1\n".utf8) else { throw URLError(.cannotParseResponse) }
            let length = data[8..<16].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            guard length <= 8 * 1024 * 1024, length <= UInt64(data.count - 16) else { throw URLError(.cannotParseResponse) }
            let index = try CircuitPerformanceDiagnostics.decode(CircuitMapArchiveIndex.self, from: data.subdata(in: 16..<16 + Int(length)))
            guard index.schema_version == 1, index.entries.allSatisfy({ entry in
                guard entry.year == year, entry.length >= 0 else { return false }
                guard let offset = entry.offset else { return entry.length == 0 }
                let available = UInt64(data.count - 16) - length
                return offset <= available && UInt64(entry.length) <= available - offset
            }) else { throw URLError(.cannotParseResponse) }
        }
    }
}


enum CircuitLoader {
    /// Charge tous les circuits du JSON. `fia_circuits.json` reste le nom
    /// canonique ; les variantes numérotées ne servent que de fallback pendant
    /// le développement si le fichier n'a pas encore été renommé dans Xcode.
    static func loadCollection() throws -> FIACircuitCollection {
        try PrototypeMapServer.cachedCollection()
    }
}

// ============================================================
// MARK: - TEAM NAME HELPER
// ============================================================


/// Bytes received of a large file (circuit background); hidden once it is complete.
// shortcut: one shared value, so two large downloads at once overwrite each other; key it by path if that shows.
@MainActor @Observable
final class CircuitDownloadProgress {
    static let shared = CircuitDownloadProgress()
    private(set) var done = 0
    private(set) var total = 0
    var fraction: Double? { total > 1 && done < total ? Double(done) / Double(total) : nil }
    func set(done: Int, total: Int) { self.done = done; self.total = total }
    func finish() { done = 0; total = 0 }
}
