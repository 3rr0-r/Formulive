import Foundation

nonisolated enum PrototypeArchiveMode {
    static var enabled: Bool { false } // Server-only prototype; ignore old import preferences.
    static func calibrationFile(year: Int) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory,in: .userDomainMask)[0]
            .appendingPathComponent("PrototypeArchiveCalibrations/\(year)/fia_calibration.json")
    }
    static var year: Int { 2026 }
}

actor PrototypeArchiveStore {
    static let shared = PrototypeArchiveStore()
    private struct Row {
        let value: [String: Any]
        let time: TimeInterval
    }
    private var tables: [String: [Row]] = [:]
    private var label: String?
    private var loaded = false
    private var path: URL {
        FileManager.default.urls(for: .applicationSupportDirectory,in: .userDomainMask)[0]
            .appendingPathComponent("PrototypeF1Archive.json")
    }

    func importFile(_ url: URL) async throws -> String {
        let data = try Data(contentsOf: url,options: .mappedIfSafe)
        try install(data)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(),withIntermediateDirectories: true)
        try data.write(to: path,options: .atomic)
        return label ?? "Archive importée"
    }

    func currentLabel() -> String? {
        if !loaded, let bytes = try? Data(contentsOf: path,options: .mappedIfSafe) { try? install(bytes) }
        return label
    }

    private func ensureLoaded() throws {
        if loaded { return }
        guard FileManager.default.fileExists(atPath: path.path) else {
            throw failure("Mode archives F1 : importe d’abord Monaco_LiveTiming_Replay.json depuis l’onglet Prototype. Le fichier se prépare avec le script fourni, sans OpenF1.")
        }
        try install(Data(contentsOf: path,options: .mappedIfSafe))
    }

    private func failure(_ message: String) -> NSError {
        NSError(domain: "F1LiveTimingArchive",code: 1,userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func install(_ data: Data) throws {
        let object = try JSONSerialization.jsonObject(with: data)
        guard let root = object as? [String: Any], root["schema_version"] as? Int == 1,
              root["source"] as? String == "F1 Live Timing archives via FastF1",
              let rawTables = root["endpoints"] as? [String: [[String: Any]]],
              let sessions = rawTables["sessions"], sessions.count == 1,
              let positions = rawTables["location"], !positions.isEmpty,
              let calibration = root["calibration"] as? [String: Any],
              let year = root["year"] as? Int else {
            throw failure("Fichier non reconnu. Sélectionne le JSON produit par prepare_livetiming_archive.py.")
        }
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let fallback = ISO8601DateFormatter()
        var prepared: [String: [Row]] = [:]
        for (endpoint,rows) in rawTables {
            prepared[endpoint] = rows.map { value in
                let text = value["date"] as? String ?? value["date_start"] as? String
                let date = text.flatMap { formatter.date(from: $0) ?? fallback.date(from: $0) }
                return Row(value: value,time: date?.timeIntervalSince1970 ?? -.infinity)
            }.sorted { $0.time < $1.time }
        }
        // This identity transform refers to positions already fitted by the
        // converter into the bundled FIA coordinates, not to raw OpenF1 XY.
        let destination = PrototypeArchiveMode.calibrationFile(year: year)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: calibration).write(to: destination,options: .atomic)
        tables = prepared; label = root["session_label"] as? String; loaded = true
        UserDefaults.standard.set(year,forKey: "prototypeArchiveYear")
    }

    func decoded<T: Decodable & Sendable>(_ type: T.Type,url: URL) throws -> T {
        try Task.checkCancellation(); try ensureLoaded()
        return try JSONDecoder().decode(type,from: query(url))
    }
    func optional<T: Decodable & Sendable>(_ type: T.Type,url: URL) throws -> T? {
        try Task.checkCancellation(); try ensureLoaded()
        guard tables[url.lastPathComponent] != nil else { return nil }
        return try decoded(type,url: url)
    }

    private struct Filter { let key: String; let op: String; let value: String }
    private func filters(_ url: URL) -> [Filter] {
        let raw = URLComponents(url: url,resolvingAgainstBaseURL: false)?.percentEncodedQuery ?? ""
        return raw.split(separator: "&").compactMap { encoded in
            let piece = String(encoded).removingPercentEncoding ?? String(encoded)
            for op in [">=","<=","!=",">","<","="] {
                if let range = piece.range(of: op) {
                    return Filter(key: String(piece[..<range.lowerBound]),op: op,value: String(piece[range.upperBound...]))
                }
            }
            return nil
        }
    }
    private func query(_ url: URL) throws -> Data {
        let endpoint = url.lastPathComponent == "location_batch" ? "location" : url.lastPathComponent
        let constraints = filters(url)
        let rows = tables[endpoint] ?? []
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let fallback = ISO8601DateFormatter()
        var lower = -TimeInterval.infinity, upper = TimeInterval.infinity
        for f in constraints where f.key == "date" || f.key == "date_start" {
            guard let d = formatter.date(from: f.value) ?? fallback.date(from: f.value) else { continue }
            if f.op.hasPrefix(">") { lower = max(lower,d.timeIntervalSince1970) }
            if f.op.hasPrefix("<") { upper = min(upper,d.timeIntervalSince1970) }
        }
        func index(_ value: TimeInterval) -> Int {
            var l=0,r=rows.count
            while l<r { let m=(l+r)/2; if rows[m].time<value { l=m+1 } else { r=m } }
            return l
        }
        let first = lower.isFinite ? index(lower) : 0
        let last = upper.isFinite ? index(upper) : rows.count
        var result: [[String: Any]] = []
        if first < last {
            for i in first..<last {
                if i % 512 == 0 { try Task.checkCancellation() }
                let row = rows[i]
                var include = true
                for f in constraints where f.key != "date" && f.key != "date_start" {
                    if f.value == "latest" { continue }
                    guard let actual = row.value[f.key] else { continue }
                    let a = String(describing: actual), b=f.value
                    let comparison: ComparisonResult
                    if let x=Double(a),let y=Double(b) { comparison = x == y ? .orderedSame : x < y ? .orderedAscending : .orderedDescending }
                    else { comparison = a.compare(b,options: .caseInsensitive) }
                    switch f.op {
                    case "=": include = include && comparison == .orderedSame
                    case "!=": include = include && comparison != .orderedSame
                    case ">=": include = include && comparison != .orderedAscending
                    case "<=": include = include && comparison != .orderedDescending
                    case ">": include = include && comparison == .orderedDescending
                    case "<": include = include && comparison == .orderedAscending
                    default: break
                    }
                    if !include { break }
                }
                if include { result.append(row.value) }
            }
        }
        return try JSONSerialization.data(withJSONObject: result)
    }
}
