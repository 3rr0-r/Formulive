import Foundation
import UIKit
import QuartzCore
import os

@MainActor
enum CircuitFramePolicy {
    /// Rate the app asks for. The system clamps it to what the display can deliver.
    static var requestedRate: Double { max(1, CIRCUIT_TARGET_FPS) }
    /// Rate reachable on a given screen (use the screen of the scene being drawn).
    static func target(for screen: UIScreen) -> Double {
        min(requestedRate, Double(screen.maximumFramesPerSecond))
    }
    static var animationInterval: Double { 1 / requestedRate }
}

/// Bounded measurements shared by main-thread drawing and background services.
/// A span is elapsed time, not CPU time. Nested spans overlap: do not sum them.
nonisolated final class CircuitPerformanceDiagnostics: @unchecked Sendable {
    static let shared = CircuitPerformanceDiagnostics()
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Circuit", category: "CircuitPerformance")
    private static let signposts = OSLog(subsystem: Bundle.main.bundleIdentifier ?? "Circuit", category: .pointsOfInterest)

    nonisolated struct Token: Sendable {
        let id: UInt64
        let name: String
        let started: CFTimeInterval
        let main: Bool
    }
    private nonisolated struct Span {
        let token: Token
        let ended: CFTimeInterval
        var milliseconds: Double { (ended - token.started) * 1000 }
    }
    private nonisolated struct TransitionWindow {
        let name: String
        let started: CFTimeInterval
        let expectedEnd: CFTimeInterval
    }

    private let lock = NSLock()
    private var nextID: UInt64 = 0
    private var active: [UInt64: Token] = [:]
    private var recent: [Span] = []
    private var writeIndex = 0
    private var context = "session=overview"
    private var renderingActive = false
    private var transitions: [TransitionWindow] = []
    private let writer = CircuitPerformanceLogWriter()

    private init() { recent.reserveCapacity(2048) }

    func begin(_ name: String, isAsync: Bool = false) -> Token? {
        guard CIRCUIT_DEBUG_PERFORMANCE_LOGS else { return nil }
        let started = CACurrentMediaTime()
        // A suspended async operation does not occupy the main thread, even
        // when its first instruction executes there.
        let main = !isAsync && Thread.isMainThread
        lock.lock()
        nextID &+= 1
        let token = Token(id: nextID, name: name, started: started, main: main)
        active[token.id] = token
        lock.unlock()
        if Self.signposts.signpostsEnabled {
            os_signpost(.begin, log: Self.signposts, name: "CircuitOperation",
                signpostID: OSSignpostID(token.id), "%{public}@", name as NSString)
        }
        return token
    }

    func end(_ token: Token?) {
        guard let token else { return }
        let ended = CACurrentMediaTime()
        if Self.signposts.signpostsEnabled {
            os_signpost(.end, log: Self.signposts, name: "CircuitOperation",
                signpostID: OSSignpostID(token.id))
        }
        let span = Span(token: token, ended: ended)
        lock.lock()
        active[token.id] = nil
        if recent.count < 2048 { recent.append(span) }
        else {
            recent[writeIndex] = span
            writeIndex = (writeIndex + 1) % 2048
        }
        lock.unlock()
    }

    func setContext(_ value: String) {
        guard CIRCUIT_DEBUG_PERFORMANCE_LOGS else { return }
        lock.lock(); context = value; lock.unlock()
    }

    func setRenderingActive(_ value: Bool) {
        guard CIRCUIT_DEBUG_PERFORMANCE_LOGS else { return }
        lock.lock(); renderingActive = value; lock.unlock()
    }

    /// This is a correlation window around a UI action, not a measured
    /// animation completion or a CPU span. It does not publish SwiftUI state.
    func noteTransition(_ name: String, expectedDuration: Double) {
        guard CIRCUIT_DEBUG_PERFORMANCE_LOGS else { return }
        let now = CACurrentMediaTime()
        lock.lock()
        transitions.removeAll { $0.expectedEnd < now - 5 }
        if transitions.count >= 8 { transitions.removeFirst() }
        transitions.append(TransitionWindow(name: name, started: now,
            expectedEnd: now + max(0, expectedDuration)))
        lock.unlock()
        log(String(format: "TRANSITION name=%@ expectedWindow=%.2fs", name, expectedDuration))
    }

    func snapshot(from start: CFTimeInterval, to end: CFTimeInterval) -> (detail: String, animating: Bool) {
        lock.lock()
        let spans = recent.filter { $0.ended >= start && $0.token.started <= end }
        let pending = active.values.filter { $0.started <= end }
        let context = self.context
        let transitionNames = transitions.filter { $0.started <= end && $0.expectedEnd >= start }
            .map(\.name)
        // Opening/selecting a menu must still report a UI stall when the
        // circuit itself is idle and has no render-counter activity.
        let animating = renderingActive || !transitionNames.isEmpty
        lock.unlock()

        func summary(main: Bool) -> String {
            let groups = Dictionary(grouping: spans.filter { $0.token.main == main }, by: { $0.token.name })
            return groups.map { name, spans in
                (name, spans.count, spans.map(\.milliseconds).max() ?? 0)
            }.sorted { $0.2 > $1.2 }.prefix(6).map {
                String(format: "%@ max=%.2fms n=%d", $0.0, $0.2, $0.1)
            }.joined(separator: "; ")
        }
        let waiting = pending.sorted { $0.started < $1.started }.prefix(4).map {
            String(format: "%@ %.0fms (%@)", $0.name, (end - $0.started) * 1000, $0.main ? "main" : "async/background")
        }.joined(separator: "; ")
        let relevantMain = spans.filter { $0.token.main }.max { $0.milliseconds < $1.milliseconds }
        let hint: String
        if let relevantMain, relevantMain.milliseconds >= 8 {
            hint = "operation_main_observee=\(relevantMain.token.name) (correlation, pas preuve de causalite)"
        } else {
            hint = "aucune_operation_main_instrumentee_lente; verifier SwiftUI/layout/LiquidGlass/GPU ou cadence iOS dans Instruments"
        }
        return ("\(context) | transitionWindow=[\(transitionNames.joined(separator: ","))] | main=[\(summary(main: true))] | autres=[\(summary(main: false))] | en_cours=[\(waiting)] | \(hint)", animating)
    }

    func log(_ message: String) {
        guard CIRCUIT_DEBUG_PERFORMANCE_LOGS else { return }
        Self.logger.notice("[CircuitPerf] \(message, privacy: .public)")
        writer.append(message)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let span = shared.begin("JSONDecode")
        defer { shared.end(span) }
        return try JSONDecoder().decode(type, from: data)
    }
}

/// File I/O and rotation never execute on the main thread. About one line per
/// two seconds during sustained drops, plus a startup/recovery/summary line.
private nonisolated final class CircuitPerformanceLogWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Circuit.performance.log", qos: .utility)
    private var warned = false // Accessed only by queue.

    func append(_ message: String) {
        queue.async { [self] in
            do {
                let root = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                    appropriateFor: nil, create: true).appendingPathComponent("CircuitPerformance", isDirectory: true)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let current = root.appendingPathComponent("performance-current.log")
                let size = (try? current.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if size >= 2_000_000 {
                    let older = root.appendingPathComponent("performance-2.log")
                    let previous = root.appendingPathComponent("performance-1.log")
                    if FileManager.default.fileExists(atPath: older.path) { try FileManager.default.removeItem(at: older) }
                    if FileManager.default.fileExists(atPath: previous.path) { try FileManager.default.moveItem(at: previous, to: older) }
                    try FileManager.default.moveItem(at: current, to: previous)
                }
                if !FileManager.default.fileExists(atPath: current.path) {
                    guard FileManager.default.createFile(atPath: current.path, contents: nil) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                }
                let handle = try FileHandle(forWritingTo: current)
                defer { try? handle.close() }
                try handle.seekToEnd()
                let line = ISO8601DateFormatter().string(from: Date()) + " [CircuitPerf] " + message + "\n"
                try handle.write(contentsOf: Data(line.utf8))
            } catch {
                if !warned {
                    warned = true
                    Logger(subsystem: "Circuit", category: "CircuitPerformance")
                        .error("[CircuitPerf] Ecriture du fichier impossible : \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }
}

extension CircuitView {
    @MainActor
    func updatePerformanceContext() {
        guard CIRCUIT_DEBUG_PERFORMANCE_LOGS else { return }
        let samples = carSamples.values.reduce(0) { $0 + $1.count }
        let value = "session=\(selectedCircuitSessionKey ?? -1) switching=\(isCircuitTransitioning) playing=\(isSessionPlaying) speed=\(playbackSpeed) scrubbing=\(isScrubbingSession) loadingCars=\(isLoadingCars) buffering=\(isCarPlaybackBuffering) downloadComplete=\(carDownloadComplete)"
            + " drivers=\(replayDrivers.count) samples=\(samples) minutes=\(carLoadedMinuteIndices.count) laps=\(followLapTiming.laps.count) progressEvents=\(sessionProgress.count)"
            + " follow=\(followedDriverNumber ?? -1) expanded=\(isFollowCardExpanded) telemetry=\(isDriverTelemetryPresented)"
            + " mode=\(String(describing: circuitSceneMode)) scene3DRequested=\(prototype3DWasRequested)"
            + " media=\(activeSessionPanel == .media) paddock=\(isPaddockExpanded) sheet=\(isCircuitInfoPresented) mapShapes=\(geographicMap?.shapes.count ?? 0)"
        CircuitPerformanceDiagnostics.shared.setContext(value)
    }
}
