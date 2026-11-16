// CircuitView+Geometry.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

extension CircuitView {
    @MainActor
    func fetchWithRetry<T>(
        _ operation: @escaping () async throws -> T,
        maxAttempts: Int = 6
    ) async throws -> T {
        var lastError: Error?

        for attempt in 1...maxAttempts {
            do {
                return try await operation()
            } catch {
                lastError = error
                guard attempt < maxAttempts else { break }

                do {
                    try await Task.sleep(nanoseconds: 500_000_000)
                } catch {
                    throw CancellationError()
                }
            }
        }

        throw lastError ?? URLError(.unknown)
    }

    var replayDriverColourIdentity: String {
        replayDrivers.map { "\($0.driver_number):\($0.team_name ?? ""):\($0.team_colour ?? "")" }
            .joined(separator: "|")
    }

    @MainActor
    func updateTeamColoursFromReplay() {
        var colours: [String: String] = [:]
        for driver in replayDrivers {
            let team = TeamNameHelper.normalized(driver.team_name ?? "")
            let colour = (driver.team_colour ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !team.isEmpty && !colour.isEmpty { colours[team] = colour }
        }
        teamColoursHex = colours
    }

    @MainActor
    func loadTeamColours(
        preferredSessionKey: Int?
    ) async {
        func fetchDrivers(sessionKey: String) async throws -> [CircuitReplayDriver] {
            try await fetchCircuitSessionOptions([CircuitReplayDriver].self, endpoint: "drivers",
                filters: ["session_key": sessionKey])
        }

        var colourMap: [String: String] = [:]

        if let preferredSessionKey {
            do {
                let drivers = try await fetchDrivers(
                    sessionKey: "\(preferredSessionKey)"
                )

                for driver in drivers {
                    let team = TeamNameHelper.normalized(driver.team_name ?? "")
                    let colour = (driver.team_colour ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)

                    guard !team.isEmpty, !colour.isEmpty else { continue }
                    colourMap[team] = colour
                }

            } catch is CancellationError {
                return
            } catch {
                print("⚠️ CircuitView selected drivers: \(error)")
            }
        }

        guard !Task.isCancelled else { return }
        teamColoursHex = colourMap
    }

    // ========================================================
    // MARK: - TRACK HELPERS
    // ========================================================

    func reorderTrackPoints(
        _ points: [CGPoint],
        startingAt controlLine: CGPoint
    ) -> [CGPoint] {
        guard points.count > 1 else { return points }

        var cleanPoints = points

        if let first = cleanPoints.first,
           let last = cleanPoints.last {
            let dx = first.x - last.x
            let dy = first.y - last.y

            if sqrt(dx * dx + dy * dy) < 0.01 {
                cleanPoints.removeLast()
            }
        }

        guard !cleanPoints.isEmpty else { return points }

        guard let nearestIndex = cleanPoints.indices.min(by: {
            let a = cleanPoints[$0]
            let b = cleanPoints[$1]

            let ax = a.x - controlLine.x
            let ay = a.y - controlLine.y
            let bx = b.x - controlLine.x
            let by = b.y - controlLine.y

            return (ax * ax + ay * ay) < (bx * bx + by * by)
        }) else {
            return cleanPoints
        }

        var reordered = Array(cleanPoints[nearestIndex...])
            + Array(cleanPoints[..<nearestIndex])

        if !reordered.isEmpty {
            let first = reordered[0]
            let dx = first.x - controlLine.x
            let dy = first.y - controlLine.y

            if sqrt(dx * dx + dy * dy) < 10 {
                reordered[0] = controlLine
            } else {
                reordered.insert(controlLine, at: 0)
            }
        }

        return reordered
    }

    func convertPoints(_ points: [[Double]]) -> [CGPoint] {
        points
            .filter { $0.count >= 2 }
            .map {
                CGPoint(
                    x: CGFloat($0[0]),
                    y: CGFloat($0[1])
                )
            }
    }

    @MainActor
    func rebuildPaddockGeometry(
        facilities: PitFacilities
    ) {
        guard let building = facilities.f1Garages else {
            garageGroups = []
            garageDisplayOffset = .zero
            return
        }

        garageDisplayOffset = FacilityGeometryHelper.paddockDisplayOffset(
            facilities: facilities,
            pitLane: pitLanePoints
        )

        garageGroups = GarageGroupBuilder.makeGroups(
            garages: facilities.garageSegments,
            building: building,
            pitLane: pitLanePoints
        )
    }

    // ========================================================
    // MARK: - PRECOMPUTE OVERLAY GEOMETRY
    // ========================================================

    @MainActor
    func rebuildOverlayGeometry(circuit: FIACircuit) {
        let performanceSpan = CircuitPerformanceDiagnostics.shared.begin("OverlayGeometry")
        defer { CircuitPerformanceDiagnostics.shared.end(performanceSpan) }
        guard trackPoints.count >= 2 else {
            sectorGeometries = []
            straightModeGeometries = []
            controlLineGeometry = nil
            cornerGeometries = []
            speedTrapGeometry = nil
            overtakeGeometries = []
            return
        }

        let sampler = TrackGeometrySampler(points: trackPoints)

        func makeMarker(
            id: String,
            label: String,
            position: TrackPosition
        ) -> MarkerOverlayGeometry {
            let source = CGPoint(
                x: CGFloat(position.x),
                y: CGFloat(position.y)
            )

            return MarkerOverlayGeometry(
                id: id,
                label: label,
                source: source,
                lapFraction: sampler.fraction(for: source),
                outwardNormal: sampler.outwardNormal(at: source),
                tangent: sampler.nearestTangent(to: source)
            )
        }

        // ----------------------------------------------------
        // Control line / point markers
        // ----------------------------------------------------

        controlLineGeometry = makeMarker(
            id: "controlLine",
            label: "",
            position: circuit.controlLine.position
        )

        speedTrapGeometry = circuit.speedTrap.map {
            makeMarker(
                id: "speedTrap",
                label: "T",
                position: $0.position
            )
        }

        cornerGeometries = (circuit.corners ?? [])
            .map {
                makeMarker(
                    id: "corner-\($0.number)",
                    label: "\($0.number)",
                    position: $0.position
                )
            }
            .sorted { $0.lapFraction < $1.lapFraction }

        var overtakes: [MarkerOverlayGeometry] = []

        if let detection = circuit.overtake?.detection {
            overtakes.append(
                makeMarker(
                    id: "overtake-detection",
                    label: "OT D",
                    position: detection.position
                )
            )
        }

        if let activation = circuit.overtake?.activation {
            overtakes.append(
                makeMarker(
                    id: "overtake-activation",
                    label: "OT A",
                    position: activation.position
                )
            )
        }

        overtakeGeometries = overtakes.sorted {
            $0.lapFraction < $1.lapFraction
        }

        // ----------------------------------------------------
        // Sectors
        // ----------------------------------------------------

        let boundaries = circuit.sectorBoundaries ?? []

        func boundary(
            exactName: String,
            fallbackContains: String
        ) -> CircuitMarker? {
            if let exact = boundaries.first(where: {
                $0.name.uppercased() == exactName.uppercased()
            }) {
                return exact
            }

            return boundaries.first(where: {
                $0.name.uppercased().contains(fallbackContains.uppercased())
            })
        }

        let s1End = boundary(
            exactName: "S1_END",
            fallbackContains: "S1"
        ).map {
            sampler.fraction(
                for: CGPoint(
                    x: CGFloat($0.position.x),
                    y: CGFloat($0.position.y)
                )
            )
        } ?? 0.33

        let s2End = boundary(
            exactName: "S2_END",
            fallbackContains: "S2"
        ).map {
            sampler.fraction(
                for: CGPoint(
                    x: CGFloat($0.position.x),
                    y: CGFloat($0.position.y)
                )
            )
        } ?? 0.66

        let sectorRanges: [(String, CGFloat, CGFloat)] = [
            ("S1", 0, s1End),
            ("S2", s1End, s2End),
            ("S3", s2End, 0)
        ]

        sectorGeometries = sectorRanges.map { range in
            let (name, start, end) = range
            let midpoint = sampler.midpointFraction(start: start, end: end)
            let labelPoint = sampler.point(at: midpoint)

            return SectorOverlayGeometry(
                id: name,
                name: name,
                points: sampler.segmentPoints(from: start, to: end),
                labelPoint: labelPoint,
                labelNormal: sampler.outwardNormal(at: labelPoint)
            )
        }

        // ----------------------------------------------------
        // Straight Mode zones
        // ----------------------------------------------------
        // Store the exact track samples and their unit outside normals.
        // The 9.5 pt visual gap is applied cheaply by Canvas because its
        // source-to-screen scale is only known at draw time.

        var straightGeometries: [StraightModeOverlayGeometry] = []

        func appendStraightMode(
            key: String,
            suffix: String,
            kind: StraightModeOverlayKind,
            marker: CircuitMarker?
        ) {
            guard let marker,
                  let endPosition = marker.endPosition else {
                return
            }

            let startSource = CGPoint(
                x: CGFloat(marker.position.x),
                y: CGFloat(marker.position.y)
            )

            let endSource = CGPoint(
                x: CGFloat(endPosition.x),
                y: CGFloat(endPosition.y)
            )

            let start = sampler.fraction(for: startSource)
            let end = sampler.fraction(for: endSource)
            let points = sampler.segmentPoints(from: start, to: end)

            guard points.count > 1 else { return }

            straightGeometries.append(
                StraightModeOverlayGeometry(
                    id: "\(key)-\(suffix)",
                    kind: kind,
                    points: points,
                    outsideNormals: sampler.outsideNormals(for: points)
                )
            )
        }

        for key in (circuit.straightMode ?? [:]).keys.sorted() {
            guard let zone = circuit.straightMode?[key] else { continue }

            appendStraightMode(
                key: key,
                suffix: "normal",
                kind: .normal,
                marker: zone.normalGrip
            )

            appendStraightMode(
                key: key,
                suffix: "low",
                kind: .lowDrag,
                marker: zone.lowGrip
            )
        }

        straightModeGeometries = straightGeometries
    }

    // ========================================================
    // MARK: - INSTALL CIRCUIT GEOMETRY
    // ========================================================

    /// Replaces the scene geometry without starting any visual animation.
    /// The caller decides whether this is the normal startup animation or the
    /// dedicated 2.8-second user-initiated circuit transition.
}
