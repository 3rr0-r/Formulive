// CircuitCarMarkers.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

@MainActor
final class CircuitCarAppearanceStore {
    struct Marker: Identifiable {
        let id: String
        let number: Int
        var source: CGPoint
        var hex: String
        var position: Int
        var firstInTeam: Bool
        var from: Double = 0
        var target: Double = 1
        var changed: TimeInterval
        var reveal: Double = 0
        var dataOpacity: Double = 1
    }
    private var markers: [String: Marker] = [:]
    private var circuitSignature: String?
    var isEmpty: Bool { markers.isEmpty }
    private let duration: TimeInterval = 0.45
    private struct Motion {
        var anchor: CGPoint
        var lastMoved: TimeInterval
    }
    private var motion: [String: Motion] = [:]
    private var motionSession: Int?
    private var lastMotionTime: TimeInterval?
    private var lastFrameWallTime: TimeInterval?

    // Source-space tolerance scales with the circuit, not with camera zoom.
    // It filters GPS jitter without depending on calibration units or a city.
    private let stationaryDelay: TimeInterval = 2
    private let staleOpacity = 0.35

    private func value(_ marker: Marker, at time: TimeInterval) -> Double {
        let p = min(max((time - marker.changed) / duration, 0), 1)
        return marker.from + (marker.target - marker.from) * p
    }

    func frame(points: [Int: CGPoint], replay: CircuitSceneReplay?, at date: Date,
               circuit: String, movementTolerance: CGFloat) -> [Marker] {
        let performanceSpan = CircuitPerformanceDiagnostics.shared.begin("CarMarkers")
        defer { CircuitPerformanceDiagnostics.shared.end(performanceSpan) }
        if circuitSignature != circuit {
            markers = [:]; motion = [:]; circuitSignature = circuit; lastMotionTime = nil
        }
        let time = date.timeIntervalSince1970
        let frameDelta = min(max(time - (lastFrameWallTime ?? time), 0), 0.1)
        lastFrameWallTime = time
        let sessionTime = replay?.timestamp(at: date) ?? 0
        if motionSession != replay?.session || replay?.playing != true
            || lastMotionTime.map({ sessionTime < $0 || sessionTime - $0 > max(2, (replay?.speed ?? 1) * 0.5) }) == true {
            motion = [:]
        }
        motionSession = replay?.session
        lastMotionTime = sessionTime
        if let replay, replay.playing {
            for (number, point) in points {
                let id = "\(replay.session):\(number)"
                var value = motion[id] ?? Motion(anchor: point, lastMoved: sessionTime)
                if hypot(point.x - value.anchor.x, point.y - value.anchor.y) > movementTolerance {
                    value.anchor = point; value.lastMoved = sessionTime
                }
                motion[id] = value
            }
        }
        let recentlyMoving = Set(motion.compactMap { id, value in
            sessionTime - value.lastMoved < 0.75 ? id : nil
        })

        let positions = replay?.positions ?? [:]
        let teams = replay?.teams ?? [:]
        let ranked = points.keys.sorted {
            let a = positions[$0] ?? Int.max, b = positions[$1] ?? Int.max
            return a == b ? $0 < $1 : a < b
        }
        var firstByTeam: [String: Int] = [:]
        let classified = Set(teams.keys).union(points.keys).sorted {
            let a = positions[$0] ?? Int.max, b = positions[$1] ?? Int.max
            return a == b ? $0 < $1 : a < b
        }
        for number in classified {
            let team = teams[number] ?? "driver-\(number)"
            if firstByTeam[team] == nil { firstByTeam[team] = number }
        }
        var active: Set<String> = []
        if let replay {
            for (index, number) in ranked.enumerated() {
                let id = "\(replay.session):\(number)"
                active.insert(id)
                guard let point = points[number] else { continue }
                let first = firstByTeam[teams[number] ?? "driver-\(number)"] == number
                var marker = markers[id] ?? Marker(id: id, number: number, source: point,
                    hex: replay.colours[number] ?? "FFFFFF", position: positions[number] ?? Int.max,
                    firstInTeam: first, changed: time + min(Double(index) * 0.012, 0.22))
                if marker.target == 0 {
                    marker.from = value(marker, at: time); marker.target = 1; marker.changed = time
                }
                marker.source = point; marker.hex = replay.colours[number] ?? marker.hex
                marker.position = positions[number] ?? Int.max; marker.firstInTeam = first
                markers[id] = marker
            }
        }
        for id in Array(markers.keys) {
            guard var marker = markers[id] else { continue }
            if !active.contains(id), marker.target != 0 {
                marker.from = value(marker, at: time); marker.target = 0; marker.changed = time
            }
            marker.reveal = value(marker, at: time)
            let othersMoving = recentlyMoving.count > (recentlyMoving.contains(id) ? 1 : 0)
            let stale = replay?.playing == true && active.contains(id) && othersMoving
                && (motion[id].map { sessionTime - $0.lastMoved >= stationaryDelay } ?? false)
            let opacityTarget = stale ? staleOpacity : 1.0
            // Short wall-time fade, independent of replay speed. Pause, a seek,
            // resumed movement or everybody stopping restores normal opacity.
            if replay?.playing != true {
                marker.dataOpacity = 1
            } else if abs(marker.dataOpacity - opacityTarget) < 0.001 {
                marker.dataOpacity = opacityTarget
            } else {
                marker.dataOpacity += (opacityTarget - marker.dataOpacity) * (1 - exp(-frameDelta / 0.15))
            }
            if !active.contains(id) { motion.removeValue(forKey: id) }
            if marker.target == 0 && marker.reveal <= 0.001 { markers.removeValue(forKey: id) }
            else { markers[id] = marker }
        }
        // SwiftUI also receives an explicit zIndex. Equal/unavailable positions
        // use a stable driver number, never dictionary iteration order.
        return markers.values.sorted {
            $0.position == $1.position ? $0.id > $1.id : $0.position > $1.position
        }
    }
}

struct CircuitCarGlassRing: Shape {
    let thickness: CGFloat
    func path(in rect: CGRect) -> Path {
        let width = min(max(thickness, 0), min(rect.width, rect.height) / 2)
        var path = Path(ellipseIn: rect)
        let inner = Path(ellipseIn: rect.insetBy(dx: width, dy: width))
        path.addPath(inner.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: rect.midX * 2, ty: 0)))
        return path
    }
}

struct CircuitCarNavigationDot: View, Equatable {
    let hex: String
    let firstInTeam: Bool
    let radius: CGFloat
    let reveal: Double
    let dataOpacity: Double
    let selected: Bool
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hex == rhs.hex && lhs.firstInTeam == rhs.firstInTeam && lhs.radius == rhs.radius
            && lhs.reveal == rhs.reveal && lhs.dataOpacity == rhs.dataOpacity && lhs.selected == rhs.selected
    }

    private var colour: Color { Color(uiColor: UIColor(hex: hex)) }
    private var rim: Color { Color(white: firstInTeam ? 0.90 : 0.35) }
    private var ringWidth: CGFloat { max(2.8, radius * 0.42) }
    private var progress: Double {
        let p = min(max(reveal, 0), 1)
        return p * p * (3 - 2 * p)
    }

    @ViewBuilder private var glass: some View {
        let ring = CircuitCarGlassRing(thickness: ringWidth)
        if #available(iOS 26.0, *) {
            // The ring is the glass surface. No opaque stroke covers its material.
            Color.clear.glassEffect(.regular.tint(rim.opacity(firstInTeam ? 0.50 : 0.38)), in: ring)
        } else {
            ring.fill(.ultraThinMaterial)
                .overlay { ring.fill(rim.opacity(0.22)) }
        }
    }

    var body: some View {
        ZStack {
            glass
            Circle().strokeBorder(rim.opacity(firstInTeam ? 0.24 : 0.18), lineWidth: 0.5)
            Circle().fill(colour).padding(ringWidth)
            if selected { Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1).padding(-3) }
        }
        .frame(width: radius * 2, height: radius * 2)
        .shadow(color: .black.opacity(0.24), radius: 2, y: 1)
        // Same opacity + 0.68...1 growth and smoothstep as corner badges.
        .scaleEffect(0.68 + 0.32 * (progress * progress * (3 - 2 * progress)))
        .opacity(progress * dataOpacity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Offline FIA-aligned geographic background
// Chemins complets et longueurs préparés une fois sur le loader ;
// seuls les chemins en cours d’apparition sont tronqués pendant le tracé.
/// Longueurs cumulées calculées une seule fois. Une recherche binaire trouve
/// l'extrémité du tracé partiel ; les chemins complets restent ceux du cache.
