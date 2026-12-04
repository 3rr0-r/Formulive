// CircuitMapBackground.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

nonisolated struct CircuitMapStrokeGeometry: Sendable {
    let points: [CGPoint]
    let cumulative: [CGFloat]
    let length: CGFloat

    init(points: [CGPoint]) {
        self.points = points
        var distances: [CGFloat] = [0]
        distances.reserveCapacity(points.count)
        for i in 1..<points.count {
            distances.append(distances[i - 1] + hypot(points[i].x - points[i - 1].x,
                                                     points[i].y - points[i - 1].y))
        }
        cumulative = distances
        length = distances.last ?? 0
    }

    func partialPath(_ progress: Double) -> Path {
        guard points.count >= 2, length > 0, progress > 0 else { return Path() }
        let target = length * CGFloat(min(1, progress))
        var lower = 1, upper = cumulative.count - 1
        while lower < upper {
            let middle = (lower + upper) / 2
            if cumulative[middle] < target { lower = middle + 1 } else { upper = middle }
        }
        let segment = lower
        let fraction = (target - cumulative[segment - 1])
            / max(cumulative[segment] - cumulative[segment - 1], 0.000001)
        let a = points[segment - 1], b = points[segment]
        let end = CGPoint(x: a.x + (b.x - a.x) * fraction, y: a.y + (b.y - a.y) * fraction)
        let path = CGMutablePath()
        path.addLines(between: Array(points.prefix(segment)))
        path.addLine(to: end)
        return Path(path)
    }
}

nonisolated struct CircuitMapShape: @unchecked Sendable {
    let path: Path
    let category: String
    let filled: Bool
    let bounds: CGRect
    let color: Color
    let stroke: StrokeStyle
    let lineLayer: Bool
    let revealStroke: CircuitMapStrokeGeometry?
    let distanceToTrack: CGFloat
    var revealStart: Double = 0
    let waterRole: M3DWaterRole
    let roadKind: M3DRoadKind

    init(path: CGPath, category: String, filled: Bool, bounds: CGRect, unitsPerMeter: CGFloat,
         revealStroke: CircuitMapStrokeGeometry? = nil, distanceToTrack: CGFloat = 0, waterRole: M3DWaterRole = .none,
         roadKind: M3DRoadKind = .none) {
        self.path = Path(path)
        self.waterRole = waterRole
        self.roadKind = roadKind
        self.revealStroke = revealStroke
        self.distanceToTrack = distanceToTrack
        self.category = category
        self.filled = filled
        self.bounds = bounds.insetBy(dx: -10 * unitsPerMeter, dy: -10 * unitsPerMeter)
        color = CIRCUIT_MAP_COLORS[category] ?? Color(white: 0.05)
        let meters: CGFloat = category == "raceway" ? 10 : category == "road" ? 5 : 2
        stroke = StrokeStyle(lineWidth: meters * unitsPerMeter, lineCap: .round, lineJoin: .round)
        lineLayer = category == "road" || category == "raceway" || !filled
    }
}

// Immutable bounding-volume trees. Every shape occurs in exactly one leaf;
// queries preserve the original drawing order, including transparent overlaps.
nonisolated struct CircuitMapSpatialIndex: Sendable {
    struct Node: Sendable {
        let bounds: CGRect
        let left: Int
        let right: Int
        let start: Int
        let count: Int
    }
    let nodes: [Node]
    let leaves: [Int]
    let ordered: [Int]

    init(shapes: [CircuitMapShape], lines: Bool) {
        let ordered = shapes.indices.filter { shapes[$0].lineLayer == lines }
        var nodes: [Node] = []
        var leaves: [Int] = []
        func build(_ indices: [Int]) -> Int {
            var bounds = CGRect.null
            for i in indices { bounds = bounds.union(shapes[i].bounds) }
            let node = nodes.count
            nodes.append(Node(bounds: bounds, left: -1, right: -1, start: 0, count: 0))
            if indices.count <= 16 {
                let start = leaves.count
                leaves.append(contentsOf: indices)
                nodes[node] = Node(bounds: bounds, left: -1, right: -1, start: start, count: indices.count)
            } else {
                let horizontal = bounds.width >= bounds.height
                let sorted = indices.sorted {
                    horizontal ? shapes[$0].bounds.midX < shapes[$1].bounds.midX
                               : shapes[$0].bounds.midY < shapes[$1].bounds.midY
                }
                let middle = sorted.count / 2
                let left = build(Array(sorted[..<middle]))
                let right = build(Array(sorted[middle...]))
                nodes[node] = Node(bounds: bounds, left: left, right: right, start: 0, count: 0)
            }
            return node
        }
        if !ordered.isEmpty { _ = build(ordered) }
        self.nodes = nodes
        self.leaves = leaves
        self.ordered = ordered
    }

    func visible(in rectangle: CGRect, shapes: [CircuitMapShape]) -> [Int] {
        guard let root = nodes.first, root.bounds.intersects(rectangle) else { return [] }
        // Overview usually contains the whole map: no tree walk or sorting.
        if rectangle.contains(root.bounds) { return ordered }
        var stack = [0]
        var result: [Int] = []
        while let index = stack.popLast() {
            let node = nodes[index]
            guard node.bounds.intersects(rectangle) else { continue }
            if node.left >= 0 {
                stack.append(node.right)
                stack.append(node.left)
            } else {
                for offset in node.start..<(node.start + node.count) {
                    let i = leaves[offset]
                    if shapes[i].bounds.intersects(rectangle) { result.append(i) }
                }
            }
        }
        result.sort()
        return result
    }
}

nonisolated struct CircuitPreparedMap: @unchecked Sendable {
    let id: String
    let shapes: [CircuitMapShape]
    let clip: Path
    let unitsPerMeter: CGFloat
    let surfaces: CircuitMapSpatialIndex
    let lines: CircuitMapSpatialIndex
}
nonisolated struct CircuitMapReport: Decodable {
    let year: Int
    let fia_circuit: String
    let fia_event: String
    let map_file: String
    let transform_file: String
}
nonisolated struct CircuitMapTransform: Decodable {
    let local_bounds_m: [Double]
    let local_meters_to_fia: [[Double]]
    struct Metrics: Decodable { let rms_m: Double; let p95_m: Double }
    let metrics: Metrics?
}
nonisolated struct CircuitMapDocument: Decodable {
    let schema_version: Int
    let coordinate_system: String
    let status: String
    let features: [Feature]
    struct Feature: Decodable {
        struct Properties: Decodable {
            let category: String
            var subcategory: String? = nil
            var tags: Tags? = nil
            struct Tags: Decodable { var bridge: String? = nil; var tunnel: String? = nil }
        }
        let properties: Properties
        let geometry: Geometry
    }
    struct Geometry: Decodable {
        let type: String
        let lines: [[[Double]]]
        let polygons: [[[[Double]]]]
        let children: [Geometry]
        enum CodingKeys: String, CodingKey { case type, coordinates, geometries }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            type = try c.decode(String.self, forKey: .type)
            lines = type == "LineString" ? [try c.decode([[Double]].self, forKey: .coordinates)] :
                type == "MultiLineString" ? try c.decode([[[Double]]].self, forKey: .coordinates) : []
            polygons = type == "Polygon" ? [try c.decode([[[Double]]].self, forKey: .coordinates)] :
                type == "MultiPolygon" ? try c.decode([[[[Double]]]].self, forKey: .coordinates) : []
            children = type == "GeometryCollection" ? try c.decode([Geometry].self, forKey: .geometries) : []
        }
    }
}
nonisolated struct CircuitMapArchiveIndex: Decodable {
    let schema_version: Int
    let entries: [Entry]
    struct Entry: Decodable {
        let year: Int
        let circuit: String
        let event: String
        let offset: UInt64?
        let length: Int
        let status: String
        let reason: String
    }
}
nonisolated struct CircuitMapArchivePayload: Decodable {
    let report: CircuitMapReport
    let map: CircuitMapDocument
    let transform: CircuitMapTransform
}
actor CircuitMapLoader {
    static let shared = CircuitMapLoader()
    /// Fonds préparés gardés en mémoire : revenir sur un circuit ne relit ni ne reprépare ses ~50 000 formes.
    // shortcut: 4 fonds au plus (NSCache les libère aussi sous pression mémoire) ; à mesurer sur appareil.
    private let prepared: NSCache<NSString, Box> = { let cache = NSCache<NSString, Box>(); cache.countLimit = 4; return cache }()
    private final class Box { let map: CircuitPreparedMap; init(_ map: CircuitPreparedMap) { self.map = map } }
    private var reports: [URL]?
    private var archives: [(url: URL, base: UInt64, size: UInt64, entry: CircuitMapArchiveIndex.Entry)]?

    // `prepared` reste : sa clé porte l'empreinte du fichier, un fond remplacé ou supprimé change de clé.
    func invalidate() { reports = nil; archives = nil }

    private func archiveData(root: URL, year: Int, circuit: String, event: String) throws -> Data? {
        if archives == nil {
            var records: [(url: URL, base: UInt64, size: UInt64, entry: CircuitMapArchiveIndex.Entry)] = []
            let urls = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
            let localMaps = CircuitFIAFiles.mapFiles()
            let localNames = Set(localMaps.map { $0.lastPathComponent })
            let candidates = urls.filter { $0.pathExtension == "f1maps" && !localNames.contains($0.lastPathComponent) } + localMaps
            for url in Set(candidates) {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let size = try file.seekToEnd()
                try file.seek(toOffset: 0)
                guard let header = try file.read(upToCount: 16), header.count == 16,
                      Array(header.prefix(8)) == Array("F1MAPS1\n".utf8) else { throw CocoaError(.fileReadCorruptFile) }
                let count = header.suffix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                guard count <= 8 * 1024 * 1024, size >= 16, count <= size - 16,
                      let data = try file.read(upToCount: Int(count)), data.count == Int(count) else { throw CocoaError(.fileReadCorruptFile) }
                let index = try JSONDecoder().decode(CircuitMapArchiveIndex.self, from: data)
                guard index.schema_version == 1 else { throw CocoaError(.fileReadCorruptFile) }
                let localYears = Set(localMaps.compactMap { Int($0.deletingLastPathComponent().lastPathComponent) })
                let entries = localMaps.contains(url) ? index.entries : index.entries.filter { !localYears.contains($0.year) }
                records += entries.map { (url, 16 + count, size, $0) }
            }
            archives = records
        }
        let matches = (archives ?? []).filter { $0.entry.year == year && $0.entry.circuit == circuit && $0.entry.event == event }
        guard !matches.isEmpty else { return nil } // Existing individual JSONs remain supported.
        guard matches.count == 1, let record = matches.first else { throw CocoaError(.fileReadCorruptFile) }
        guard let offset = record.entry.offset else {
            #if DEBUG
            print("Circuit map \(circuit): \(record.entry.status) — \(record.entry.reason)")
            #endif
            throw CocoaError(.fileNoSuchFile)
        }
        guard record.entry.length > 0, record.entry.length <= 256 * 1024 * 1024,
              record.base <= record.size, offset <= record.size - record.base,
              UInt64(record.entry.length) <= record.size - record.base - offset else { throw CocoaError(.fileReadCorruptFile) }
        let file = try FileHandle(forReadingFrom: record.url)
        defer { try? file.close() }
        try file.seek(toOffset: record.base + offset)
        guard let data = try file.read(upToCount: record.entry.length), data.count == record.entry.length else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    /// Fond téléchargé seul pour ce circuit (`FIAResources/<année>/maps/`), prioritaire sur l'archive entière.
    private static func singleEntry(year: Int, circuit: String, event: String) -> (data: Data, sha256: String)? {
        let folder = CircuitFIAFiles.file(year: year, name: "maps")
        let names = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for url in names where url.lastPathComponent.hasSuffix(".meta.json") {
            guard let meta = (try? Data(contentsOf: url)).flatMap({ try? JSONDecoder().decode(CircuitMapEntryMeta.self, from: $0) }),
                  meta.circuit == circuit, meta.event == event, !meta.file.contains("/"),
                  let data = try? Data(contentsOf: folder.appendingPathComponent(meta.file)) else { continue }
            return (data, meta.sha256)
        }
        return nil
    }

    func load(root: URL, year: Int, circuit: String, event: String, allowReview: Bool,
              trackReference: [CGPoint]) throws -> CircuitPreparedMap? {
        let versionFile = CircuitFIAFiles.file(year: year,name: "CircuitMaps_\(year).f1maps").appendingPathExtension("version.json")
        let single = Self.singleEntry(year: year, circuit: circuit, event: event)
        let revision = single?.sha256 ?? (try? Data(contentsOf: versionFile)).flatMap {
            try? JSONDecoder().decode(CircuitFIAResource.self,from: $0).sha256
        } ?? ""
        let id = "\(year)|\(circuit)|\(event)|\(allowReview)|\(revision)"
        if let hit = prepared.object(forKey: id as NSString) { return hit.map }
        let decoder = JSONDecoder()
        let map: CircuitMapDocument
        let transform: CircuitMapTransform
        if let data = try single?.data ?? archiveData(root: root, year: year, circuit: circuit, event: event) {
            let payload = try decoder.decode(CircuitMapArchivePayload.self, from: data)
            guard payload.report.year == year, payload.report.fia_circuit == circuit,
                  payload.report.fia_event == event else { throw CocoaError(.fileReadCorruptFile) }
            map = payload.map; transform = payload.transform
        } else {
            if reports == nil {
                let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
                reports = (enumerator?.allObjects as? [URL] ?? []).filter { $0.lastPathComponent.hasSuffix("_report.json") }.sorted { $0.path < $1.path }
            }
            // Exact FIA identity; no aliases or match to a different season.
            var matches: [(folder: URL, report: CircuitMapReport)] = []
            for url in reports ?? [] {
                if let data = try? Data(contentsOf: url), let report = try? decoder.decode(CircuitMapReport.self, from: data),
                   report.year == year, report.fia_circuit == circuit, report.fia_event == event {
                    matches.append((url.deletingLastPathComponent(), report))
                }
            }
            guard matches.count == 1, let match = matches.first else {
                #if DEBUG
                print("Circuit map \(year)/\(circuit): expected one report, found \(matches.count)")
                #endif
                return nil
            }
            let folder = match.folder
            // Filenames come from the export manifest, not aliases or folder names.
            let names = [match.report.map_file, match.report.transform_file]
            guard names.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\\") }) else { return nil }
            map = try decoder.decode(CircuitMapDocument.self, from: Data(contentsOf: folder.appendingPathComponent(match.report.map_file)))
            transform = try decoder.decode(CircuitMapTransform.self, from: Data(contentsOf: folder.appendingPathComponent(match.report.transform_file)))
        }
        let qualityOK = transform.metrics.map {
            $0.rms_m.isFinite && $0.p95_m.isFinite && $0.rms_m >= 0 && $0.p95_m >= 0 && $0.rms_m <= 20 && $0.p95_m <= 40
        } ?? false
        guard map.schema_version == 3, map.coordinate_system == "fia_image_units_not_WGS84",
              map.status == "alignment_candidate" || (map.status == "needs_review" && (qualityOK || allowReview)) else {
            #if DEBUG
            print("Circuit map \(id): no usable calibration (\(map.status))")
            #endif
            return nil
        }
        if map.status == "needs_review" && qualityOK {
            #if DEBUG
            print("Circuit map \(id): calibrated within RMS/P95 limits; review note retained")
            #endif
        }
        let m = transform.local_meters_to_fia, b = transform.local_bounds_m
        guard m.count == 3, m.allSatisfy({ $0.count == 3 && $0.allSatisfy(\.isFinite) }),
              b.count == 4, b.allSatisfy(\.isFinite), b[2] > b[0], b[3] > b[1] else { return nil }
        let units = hypot(m[0][0], m[1][0])
        guard units > 0, abs(m[0][0]*m[1][1]-m[0][1]*m[1][0]) > 1e-12 else { return nil }
        let clip = CGMutablePath()
        for (i, p) in [[b[0],b[1]], [b[2],b[1]], [b[2],b[3]], [b[0],b[3]]].enumerated() {
            let point = CGPoint(x: m[0][0]*p[0]+m[0][1]*p[1]+m[0][2], y: m[1][0]*p[0]+m[1][1]*p[1]+m[1][2])
            if i == 0 { clip.move(to: point) } else { clip.addLine(to: point) }
        }
        clip.closeSubpath()
        var shapes: [CircuitMapShape] = []
        func path(_ rings: [[[Double]]], closed: Bool) -> CGPath? {
            let result = CGMutablePath()
            for ring in rings {
                guard ring.count >= (closed ? 3 : 2), ring.allSatisfy({ $0.count >= 2 && $0[0].isFinite && $0[1].isFinite }) else { continue }
                result.move(to: CGPoint(x: ring[0][0], y: ring[0][1]))
                for p in ring.dropFirst() { result.addLine(to: CGPoint(x: p[0], y: p[1])) }
                if closed { result.closeSubpath() }
            }
            return result.isEmpty ? nil : result.copy()
        }
        func append(_ geometry: CircuitMapDocument.Geometry, category: String, role: M3DWaterRole, road: M3DRoadKind) {
            for polygon in geometry.polygons {
                if let p = path(polygon, closed: true) { shapes.append(CircuitMapShape(path: p, category: category, filled: true, bounds: p.boundingBoxOfPath, unitsPerMeter: CGFloat(units), waterRole: role, roadKind: road)) }
            }
            // Les lignes d'eau (ruisseaux) ressemblaient à des frontières entre sections de carte : seules les surfaces d'eau sont dessinées.
            for line in geometry.lines where category != "water" {
                if let p = path([line], closed: false) {
                    var points = line.map { CGPoint(x: $0[0], y: $0[1]) }
                    func distance(_ point: CGPoint) -> CGFloat {
                        var best: CGFloat = .greatestFiniteMagnitude
                        for reference in trackReference {
                            let dx = point.x - reference.x, dy = point.y - reference.y
                            best = min(best, dx * dx + dy * dy)
                        }
                        return best == .greatestFiniteMagnitude ? 0 : best
                    }
                    // Commencer du côté le plus proche de la piste, sans
                    // changer la géométrie ni l'orientation du chemin complet.
                    let firstDistance = distance(points[0]), lastDistance = distance(points[points.count - 1])
                    let proximity = min(firstDistance, lastDistance, distance(points[points.count / 2]))
                    if lastDistance < firstDistance { points.reverse() }
                    shapes.append(CircuitMapShape(path: p, category: category, filled: false,
                        bounds: p.boundingBoxOfPath, unitsPerMeter: CGFloat(units),
                        revealStroke: CircuitMapStrokeGeometry(points: points), distanceToTrack: proximity, waterRole: role, roadKind: road))
                }
            }
            for child in geometry.children { append(child, category: category, role: role, road: road) }
        }
        for feature in map.features {
            try Task.checkCancellation()
            let properties = feature.properties
            append(feature.geometry, category: properties.category, role: M3DWaterRole(category: properties.category,
                subcategory: properties.subcategory, bridge: properties.tags?.bridge.map { $0 != "no" } ?? false),
                road: M3DRoadKind(category: properties.category, subcategory: properties.subcategory,
                    tunnel: properties.tags?.tunnel.map { $0 != "no" } ?? false))
        }
        let order = ["other", "green", "agriculture", "forest", "water", "building", "road", "raceway"]
        // Rangement par couche en une passe (ordre conservé dans chaque couche) : un tri de 50 000 formes coûtait 0,4 s.
        var layers = [[CircuitMapShape]](repeating: [], count: order.count)
        for shape in shapes { layers[order.firstIndex(of: shape.category) ?? 0].append(shape) }
        shapes = Array(layers.joined())
        guard !shapes.isEmpty, let immutableClip = clip.copy() else { return nil }
        // Préparation unique hors du thread UI. L'ordre de peinture ne change
        // pas : seul le départ de chaque chemin dépend de sa proximité.
        let revealOrder = shapes.indices.filter { shapes[$0].lineLayer }.sorted {
            let a = shapes[$0].distanceToTrack, b = shapes[$1].distanceToTrack
            return a == b ? $0 < $1 : a < b
        }
        let stagger = min(0.75, max(0, CIRCUIT_MAP_ROAD_STAGGER))
        for (rank, index) in revealOrder.enumerated() {
            shapes[index].revealStart = stagger * Double(rank) / Double(max(1, revealOrder.count - 1))
        }
        let result = CircuitPreparedMap(id: id, shapes: shapes, clip: Path(immutableClip), unitsPerMeter: CGFloat(units),
            surfaces: CircuitMapSpatialIndex(shapes: shapes, lines: false),
            lines: CircuitMapSpatialIndex(shapes: shapes, lines: true))
        if !revision.isEmpty { prepared.setObject(Box(result), forKey: id as NSString) }
        #if DEBUG
        print("Circuit map \(id): loaded \(shapes.count) shapes (\(map.status))")
        #endif
        return result
    }
}
struct CircuitGeographicDrawing: View, Equatable {
    let map: CircuitPreparedMap
    let camera: CGAffineTransform
    let lines: Bool?
    var lineProgress: Double = 1
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.map.id == rhs.map.id && lhs.camera == rhs.camera && lhs.lines == rhs.lines
            && lhs.lineProgress == rhs.lineProgress
    }
    var body: some View {
        if lines == nil && lineProgress >= 1 {
            CircuitCachedGeographicDrawing(map: map,camera: camera)
        } else {
            CircuitGeographicVectorDrawing(map: map,camera: camera,lines: lines,lineProgress: lineProgress)
        }
    }
}

private struct CircuitGeographicVectorDrawing: View {
    let map: CircuitPreparedMap
    let camera: CGAffineTransform
    let lines: Bool?
    var lineProgress: Double = 1
    var body: some View {
        Canvas { context, size in
            let span = CircuitPerformanceDiagnostics.shared.begin("MapDraw")
            defer { CircuitPerformanceDiagnostics.shared.end(span) }
            let determinant = camera.a * camera.d - camera.b * camera.c
            guard determinant.isFinite, abs(determinant) > 1e-12 else { return }
            let visible = CGRect(origin: .zero, size: size).applying(camera.inverted())
            context.opacity = min(1, max(0, CIRCUIT_MAP_OPACITY))
            context.concatenate(camera)
            context.clip(to: map.clip)
            func draw(_ index: CircuitMapSpatialIndex) {
                for i in index.visible(in: visible, shapes: map.shapes) {
                    let shape = map.shapes[i]
                    let fraction = shape.lineLayer
                        ? min(1, max(0, (lineProgress - shape.revealStart) / (1 - shape.revealStart))) : 1
                    guard fraction > 0 else { continue }
                    if shape.filled {
                        var filledContext = context
                        if shape.lineLayer { filledContext.opacity *= fraction }
                        filledContext.fill(shape.path, with: .color(shape.color), style: FillStyle(eoFill: true))
                    } else if fraction >= 1 {
                        context.stroke(shape.path, with: .color(shape.color), style: shape.stroke)
                    } else if let stroke = shape.revealStroke {
                        context.stroke(stroke.partialPath(fraction), with: .color(shape.color), style: shape.stroke)
                    }
                }
            }
            // Keep surfaces before lines, exactly as in the two previous Canvases.
            if lines != true { draw(map.surfaces) }
            if lines != false { draw(map.lines) }
        }
    }
}
struct CircuitGeographicBackground: View, Animatable, Equatable {
    let map: CircuitPreparedMap?
    let camera: CGAffineTransform
    let sourceCenter: CGPoint
    var progress: Double
    var opacity: Double
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.map?.id == rhs.map?.id && lhs.camera == rhs.camera && lhs.sourceCenter == rhs.sourceCenter
            && lhs.progress == rhs.progress && lhs.opacity == rhs.opacity
    }
    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(progress, opacity) }
        set { progress = newValue.first; opacity = newValue.second }
    }
    var body: some View {
        ZStack {
            if let map {
                // La progression propre au fond est animée de 0 à 1 sur
                // l'intervalle 25 % du tracé -> 150 % de sa durée.
                let linesProgress = min(1, max(0, progress))
                let surfacesProgress = linesProgress
                if linesProgress >= 1 && surfacesProgress >= 1 {
                    CircuitGeographicDrawing(map: map, camera: camera, lines: nil).equatable()
                        .transition(.identity)
                } else {
                    if surfacesProgress > 0 {
                        CircuitGeographicDrawing(map: map, camera: camera, lines: false).equatable()
                            .opacity(surfacesProgress)
                            .transition(.identity)
                    }
                    if linesProgress >= 1 {
                        CircuitGeographicDrawing(map: map, camera: camera, lines: true).equatable()
                            .transition(.identity)
                    } else if linesProgress > 0 {
                        CircuitGeographicDrawing(map: map, camera: camera, lines: true, lineProgress: linesProgress).equatable()
                            .transition(.identity)
                    }
                }
            }
        }
        .opacity(opacity)
        .allowsHitTesting(false)
    }
}

// Stable inputs only: a replay timestamp must never invalidate the static track.

// A transient viewport cache, regenerated from the vector source after camera
// motion settles. Replay frames then composite one Retina image behind glass.
// Animated reveal and camera motion continue to use the original vector paths.
nonisolated enum CircuitMapViewportPaint {
    struct Key: Equatable, Sendable {
        let map: String
        let camera: CGAffineTransform
        let size: CGSize
        let scale: CGFloat
        let opacity: Double
    }
    struct Shape: @unchecked Sendable {
        let path: CGPath
        let rgba: [CGFloat]
        let filled: Bool
        let stroke: StrokeStyle
    }
    struct Paint: @unchecked Sendable {
        let key: Key
        let clip: CGPath
        let shapes: [Shape]
    }
    @MainActor static func prepare(map: CircuitPreparedMap,key: Key) throws -> Paint {
        let span=CircuitPerformanceDiagnostics.shared.begin("MapCachePrepare")
        defer { CircuitPerformanceDiagnostics.shared.end(span) }
        let determinant=key.camera.a*key.camera.d-key.camera.b*key.camera.c
        guard abs(determinant)>1e-12 else { throw URLError(.cannotDecodeContentData) }
        let visible=CGRect(origin: .zero,size: key.size).applying(key.camera.inverted())
        let indices=map.surfaces.visible(in: visible,shapes: map.shapes)
            + map.lines.visible(in: visible,shapes: map.shapes)
        var colours: [String:[CGFloat]]=[:]
        var shapes: [Shape]=[];shapes.reserveCapacity(indices.count)
        for i in indices {
            let shape=map.shapes[i]
            let rgba: [CGFloat]
            if let cached=colours[shape.category] { rgba=cached }
            else {
                var r: CGFloat=0,g: CGFloat=0,b: CGFloat=0,a: CGFloat=1
                UIColor(shape.color).getRed(&r,green: &g,blue: &b,alpha: &a)
                rgba=[r,g,b,a*CGFloat(key.opacity)];colours[shape.category]=rgba
            }
            shapes.append(Shape(path: shape.path.cgPath,rgba: rgba,filled: shape.filled,stroke: shape.stroke))
        }
        return Paint(key: key,clip: map.clip.cgPath,shapes: shapes)
    }
    static func draw(_ paint: Paint) throws -> CGImage {
        let span=CircuitPerformanceDiagnostics.shared.begin("MapCacheRaster",isAsync: true)
        defer { CircuitPerformanceDiagnostics.shared.end(span) }
        try Task.checkCancellation()
        let key=paint.key,scale=key.scale
        let width=Int(ceil(key.size.width*scale)),height=Int(ceil(key.size.height*scale))
        guard width>0,height>0,width<=8192,height<=8192,width*height<=20_000_000,
              let space=CGColorSpace(name: CGColorSpace.sRGB),
              let context=CGContext(data: nil,width: width,height: height,bitsPerComponent: 8,
                bytesPerRow: width*4,space: space,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw URLError(.cannotDecodeContentData)
        }
        // CGImage is displayed upright by Image(decorative:scale:orientation:).
        context.translateBy(x: 0,y: CGFloat(height));context.scaleBy(x: scale,y: -scale)
        context.setAllowsAntialiasing(true)
        context.concatenate(key.camera)
        context.addPath(paint.clip);context.clip()
        for shape in paint.shapes {
            try Task.checkCancellation()
            let c=shape.rgba
            context.addPath(shape.path)
            if shape.filled {
                context.setFillColor(red: c[0],green: c[1],blue: c[2],alpha: c[3])
                context.drawPath(using: .eoFill)
            } else {
                context.setStrokeColor(red: c[0],green: c[1],blue: c[2],alpha: c[3])
                context.setLineWidth(shape.stroke.lineWidth);context.setLineCap(shape.stroke.lineCap)
                context.setLineJoin(shape.stroke.lineJoin);context.setMiterLimit(shape.stroke.miterLimit)
                context.setLineDash(phase: shape.stroke.dashPhase,lengths: shape.stroke.dash)
                context.strokePath()
            }
        }
        try Task.checkCancellation()
        guard let image=context.makeImage() else { throw URLError(.cannotDecodeContentData) }
        return image
    }
}

/// Dernière image de carte rastérisée. La vue 2D est détruite quand la 3D est affichée ; sans ce cache, son retour
/// montrait pendant ~0,5 s le dessin vectoriel de secours (artefacts de triangles/hachures sur le sol).
@MainActor
private enum CircuitMapImageCache {
    static var entry: (key: CircuitMapViewportPaint.Key, image: CGImage)?
}

@MainActor
private struct CircuitCachedGeographicDrawing: View {
    let map: CircuitPreparedMap
    let camera: CGAffineTransform
    @Environment(\.displayScale) private var displayScale
    @State private var image: CGImage?
    @State private var imageKey: CircuitMapViewportPaint.Key?
    var body: some View {
        GeometryReader { geometry in
            let key=CircuitMapViewportPaint.Key(map: map.id,camera: camera,size: geometry.size,
                scale: max(1,displayScale),opacity: min(1,max(0,CIRCUIT_MAP_OPACITY)))
            ZStack(alignment: .topLeading) {
                if let image = (imageKey == key ? image : nil)
                    ?? (CircuitMapImageCache.entry?.key == key ? CircuitMapImageCache.entry?.image : nil) {
                    Image(decorative: image,scale: key.scale,orientation: .up)
                        .resizable().interpolation(.high)
                        .frame(width: key.size.width,height: key.size.height)
                } else {
                    CircuitGeographicVectorDrawing(map: map,camera: camera,lines: nil)
                }
            }
            .task(id: key) {
                guard key.size.width>0,key.size.height>0,imageKey != key,CircuitMapImageCache.entry?.key != key else { return }
                do {
                    // No bitmap per animation frame. Cancel until the camera
                    // stops; the vector drawing remains visible meanwhile.
                    try await Task.sleep(for: .milliseconds(100))
                    let paint=try CircuitMapViewportPaint.prepare(map: map,key: key)
                    let started=Date()
                    let worker=Task.detached(priority: .utility) { try CircuitMapViewportPaint.draw(paint) }
                    let rendered=try await withTaskCancellationHandler(operation: { try await worker.value },
                        onCancel: { worker.cancel() })
                    try Task.checkCancellation()
                    var transaction=Transaction(animation: nil);transaction.disablesAnimations=true
                    withTransaction(transaction) { image=rendered;imageKey=key }
                    CircuitMapImageCache.entry=(key,rendered)
                    CircuitPerformanceDiagnostics.shared.log("MAP_VIEWPORT_CACHE ready shapes=\(paint.shapes.count) pixels=\(rendered.width)x\(rendered.height) seconds=\(Date().timeIntervalSince(started))")
                } catch is CancellationError {} catch {
                    // Keep the original vector view if caching is unavailable.
                    CircuitPerformanceDiagnostics.shared.log("MAP_VIEWPORT_CACHE vectorFallback error=\(error.localizedDescription)")
                }
            }
        }
        .allowsHitTesting(false)
    }
}
