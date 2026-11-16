// CircuitModels.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

struct FIACircuitCollection: Decodable {
    let circuits: [FIACircuit]
}

struct FIACircuit: Decodable {
    let metadata: CircuitMetadata
    let track: CircuitTrack
    let corners: [CircuitCorner]?
    let controlLine: ControlLine
    let sectorBoundaries: [CircuitMarker]?
    let speedTrap: CircuitMarker?
    let overtake: OvertakeMarkers?
    let straightMode: [String: StraightModeZone]?
    let pitLane: PitLane?
    let pitFacilities: PitFacilities?
    let circuitData: CircuitData?
    var menuID: String { "\(metadata.year)|\(metadata.event)|\(metadata.circuit)" }
}

struct CircuitMetadata: Decodable {
    let year: Int
    let event: String
    let circuit: String
    let circuit_key: Int?
    let meeting_key: Int?
    let location: String?
    let circuit_short_name: String?
}

struct CircuitTrack: Decodable {
    let spline: CircuitSpline
    let officialLengthMeters: Double?
}

struct CircuitSpline: Decodable {
    let degree: Int
    let periodic: Bool
    let knots: [Double]
    let controlX: [Double]
    let controlY: [Double]
}

struct TrackPosition: Decodable {
    let x: Double
    let y: Double
    let distanceAlongTrackMeters: Double?
    let distanceAlongTrackFraction: Double?
}

struct CircuitCorner: Decodable {
    let number: Int
    let position: TrackPosition
}

struct ControlLine: Decodable {
    let name: String
    let kind: String
    let position: TrackPosition
}

struct CircuitMarker: Decodable {
    let name: String
    let kind: String
    let reference: String?
    let relation: String?
    let referenceTurn: Int?
    let offsetMeters: Double?
    let position: TrackPosition
    let endPosition: TrackPosition?
}

struct OvertakeMarkers: Decodable {
    let detection: CircuitMarker?
    let activation: CircuitMarker?
}

struct StraightModeZone: Decodable {
    let normalGrip: CircuitMarker?
    let lowGrip: CircuitMarker?
}

struct CircuitData: Decodable {
    let sectorLengthsKm: [String: Double]?
    let circuitCentrelineLengthKm: Double?
}

struct PitLane: Decodable {
    let detected: Bool
    let points: [[Double]]
}

struct PitFacilities: Decodable {
    let f1Garages: F1Garages?
    let garageSegments: [GarageSegment]
    let pitstopZones: [PitstopZone]

    /// Number of physical garage slots, not number of rendered segments.
    /// A depth-split garage (for example one number shared by two teams)
    /// must count only once for zoom/pan sizing.
    var physicalGarageCount: Int {
        let slots = Set(garageSegments.map { garage in
            garage.label ?? garage.number.map(String.init) ?? "index-\(garage.index)"
        })
        return max(slots.count, 1)
    }
}

struct F1Garages: Decodable {
    let label: String?
    let geometry: FacilityGeometry
}

struct FacilityCenter: Decodable {
    let x: Double
    let y: Double
}

struct FacilityGeometry: Decodable {
    let polygon: [[Double]]
    let center: FacilityCenter?
    let widthPixels: Double?
    let depthPixels: Double?
    let rotationRadians: Double?
    let centerline: [[Double]]?
    let frontEdge: [[Double]]?
    let backEdge: [[Double]]?
}

struct GarageSegment: Decodable {
    let index: Int
    let number: Int?
    let label: String?
    let occupant: String?
    let type: String?
    let filled: Bool?

    // New extractor fields. They are optional so old JSON files remain valid.
    // When depthCount > 1, several GarageSegment entries may share the same
    // garage number while occupying different portions of its depth.
    let depthIndex: Int?
    let depthCount: Int?
    let depthFraction: Double?

    let geometry: FacilityGeometry?

    var isDepthSplit: Bool {
        (depthCount ?? 1) > 1
    }
}

struct PitstopZone: Decodable {
    let team: String
    let style: String?
    let index: Int
    let geometry: FacilityGeometry?
    let garageNumbers: [Int]?
}

// ============================================================
// MARK: - ERRORS
// ============================================================

enum CircuitError: Error {
    case fileNotFound
    case emptyCollection
    case invalidSpline
}

// ============================================================
// MARK: - CIRCUIT LOADER
// ============================================================

// Generated FIA assets survive application restarts and work offline.
