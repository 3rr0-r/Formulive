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
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 180
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        do {
            guard var components = URLComponents(string: base) else { throw URLError(.badURL) }
            if components.path.isEmpty || components.path == "/" { components.path = "/v1" }
            guard let resourceBase = components.string else { throw URLError(.badURL) }
            let url = try CircuitLocalURL.make(base: resourceBase, endpoint: "fia/resources",
                filters: [URLQueryItem(name: "year", value: String(year))])
            let (data, response) = try await CircuitTransfer.data(for: URLRequest(url: url), network: session)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let manifest = try CircuitPerformanceDiagnostics.decode(CircuitFIAManifest.self, from: data)
            guard manifest.schema_version == 1, manifest.year == year else { throw URLError(.cannotParseResponse) }
            let allowed = Set(["fia_circuits.json", "fia_calibration.json", "CircuitMaps_\(year).f1maps"])
            for resource in manifest.resources where includeMaps || !resource.name.hasSuffix(".f1maps") {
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
                    // Hashes also detect changed content with an equal/coarse timestamp.
                    let cachedBytes = try? Data(contentsOf: target,options: .mappedIfSafe)
                    let cachedHash = cachedBytes.map { data in SHA256.hash(data: data).map { String(format: "%02x",$0) }.joined() }
                    if let previous, cachedHash == previous.sha256 {
                        if previous.sha256 == resource.sha256 {
                            if previous.updated_at != resource.updated_at {
                                try AppDownloadCommit.shared.write(token: commitToken) {
                                    try JSONEncoder().encode(resource).write(to: versionURL, options: .atomic)
                                }
                            }
                            continue
                        }
                    }
                    let downloadURL = try CircuitLocalURL.make(base: resourceBase,
                        endpoint: "fia/resource/\(year)/\(resource.name)", filters: [])
                    let (temporary, response) = try await CircuitTransfer.download(for: URLRequest(url: downloadURL), network: session)
                    defer { try? FileManager.default.removeItem(at: temporary) }
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                    let bytes = try Data(contentsOf: temporary, options: .mappedIfSafe)
                    let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                    guard bytes.count == resource.size, hash == resource.sha256 else { throw URLError(.cannotDecodeContentData) }
                    try await validate(bytes, name: resource.name, year: year)
                    try Task.checkCancellation()
                    try AppDownloadCommit.shared.write(token: commitToken) {
                        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try bytes.write(to: target, options: .atomic)
                        try JSONEncoder().encode(resource).write(to: versionURL, options: .atomic)
                    }
                    changed = true
                    print("Circuit FIA updated: \(year)/\(resource.name), \(resource.updated_at)")
                } catch is CancellationError { return changed } catch {
                    print("Circuit FIA resource \(resource.name): \(error.localizedDescription)")
                }
            }
        } catch {
            print("Circuit FIA version check: \(error.localizedDescription)")
        }
        return changed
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
