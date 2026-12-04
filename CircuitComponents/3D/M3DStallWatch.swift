//
//  M3DStallWatch.swift
//  Debug : journal des blocages du thread principal.
//

import SwiftUI
import RealityKit
import UIKit
import QuartzCore
import simd

/// Debug : journalise les blocages du thread principal pendant la préparation 3D, avec la phase en cours.
nonisolated final class M3DStallWatch: @unchecked Sendable {
    static let shared = M3DStallWatch()
    private let lock = NSLock()
    private var phaseValue = "", stalledPhase = "", lastBeat = CACurrentMediaTime()
    private var timer: DispatchSourceTimer?
    var phase: String {
        get { lock.lock(); defer { lock.unlock() }; return phaseValue }
        set { guard CIRCUIT_DEBUG_PERFORMANCE_LOGS else { return }; lock.lock(); phaseValue = newValue; lock.unlock() }
    }
    func start(_ first: String) {
        guard CIRCUIT_DEBUG_PERFORMANCE_LOGS else { return }
        stop(); phase = first
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        t.schedule(deadline: .now(), repeating: .milliseconds(20))
        t.setEventHandler { [self] in
            lock.lock()
            if CACurrentMediaTime() - lastBeat > 0.03 { stalledPhase = phaseValue }
            lock.unlock()
            DispatchQueue.main.async { [self] in
                let now = CACurrentMediaTime()
                lock.lock(); let gap = now - lastBeat, where_ = stalledPhase; lastBeat = now; lock.unlock()
                if gap > 0.045 { CircuitPerformanceDiagnostics.shared.log("MAIN_STALL \(Int(gap * 1000))ms phase=\(where_)") }
            }
        }
        lastBeat = CACurrentMediaTime(); timer = t; t.resume()
    }
    func stop() { timer?.cancel(); timer = nil }
}
