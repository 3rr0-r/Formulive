import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeDriverCareerTimeline: View {
    struct SeasonMarker {
        let year: Int
        let constructors: [String]
        let championshipPosition: Int?
    }

    let seasons: [SeasonMarker]
    let grandsPrix: [Int: Int]
    let media: HomeDriverMedia
    let isEngine: Bool
    @Binding var selection: Int?

    init(markers: [SeasonMarker], grandsPrix: [Int: Int], media: HomeDriverMedia,
         isEngine: Bool = false, selection: Binding<Int?>) {
        seasons = markers
        self.grandsPrix = grandsPrix
        self.media = media
        self.isEngine = isEngine
        _selection = selection
    }

    init(seasons: [HomeDriverArchive.Season], grandsPrix: [Int: Int], media: HomeDriverMedia, selection: Binding<Int?>) {
        self.init(markers: seasons.map {
            SeasonMarker(year: $0.year, constructors: $0.constructors,
                         championshipPosition: $0.championshipWon ? 1 : $0.positionText.flatMap { Int($0) })
        }, grandsPrix: grandsPrix, media: media, selection: selection)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOrigin: Double?
    @State private var position: Double?
    @State private var hovered: Int?
    @State private var motion: Coast?

    private typealias Pan = HomeLapTimesChart.PanMotion

    private struct Coast {
        let outgoing: Pan
        let recoil: Pan?
        let year: Int?
        let pulse: Bool
        var finish: Date {
            let last = recoil ?? outgoing
            return last.startedAt.addingTimeInterval(last.duration)
        }

        func position(at date: Date) -> Double {
            if let recoil, date >= recoil.startedAt { return recoil.position(at: date) }
            return outgoing.position(at: date)
        }
    }

    private struct Career {
        let years: [Int]
        let changes: [Int: [String]]
        let podiums: [Int: Int]

        init(seasons: [SeasonMarker], showFullBranding: Bool) {
            let sorted = seasons.sorted { $0.year < $1.year }
            years = sorted.map(\.year)
            var previous = Set<String>()
            var changes: [Int: [String]] = [:]
            var podiums: [Int: Int] = [:]
            for season in sorted {
                if showFullBranding, Set(season.constructors) != previous {
                    changes[season.year] = season.constructors
                } else {
                    let newTeams = season.constructors.filter { !previous.contains($0) }
                    if !newTeams.isEmpty { changes[season.year] = newTeams }
                }
                previous = Set(season.constructors)
                if let place = season.championshipPosition,
                   (1...3).contains(place) {
                    podiums[season.year] = place
                }
            }
            self.changes = changes
            self.podiums = podiums
        }

        func landing(for throwTarget: Double, from origin: Double) -> Double {
            // If inertia ends in an inactive stretch, carry it to the first season beyond it.
            for (before, after) in zip(years, years.dropFirst()) where after - before > 1 {
                let start = Double(before)
                let end = Double(after)
                if throwTarget > origin, start < throwTarget, throwTarget < end { return end }
                if throwTarget < origin, start < throwTarget, throwTarget < end { return start }
            }
            return throwTarget
        }
    }

    var body: some View {
        let career = Career(seasons: seasons, showFullBranding: isEngine)
        if let first = career.years.first, let last = career.years.last {
            let count = min(5, last - first + 1)
            let initial = Double(selection ?? first)
            HStack(spacing: 10) {
                VStack(spacing: 2) {
                    GeometryReader { geometry in
                        let slot = max(1, (geometry.size.width - 2) / CGFloat(count))
                        let schedule = AnimationTimelineSchedule.animation(minimumInterval: 1.0 / 60, paused: motion == nil)
                        SwiftUI.TimelineView(schedule) { frame in
                            let raw = motion?.position(at: frame.date) ?? position ?? initial
                            let edge = clamp(raw, first: first, last: last)
                            let start = reduceMotion ? edge : edge + Pan.resisted(raw - edge, length: Double(count))
                            VStack(spacing: 2) {
                                HomeDriverCareerTicks(center: start, count: count, first: first, last: last,
                                                      available: Set(career.years), grandsPrix: grandsPrix,
                                                      changes: career.changes, podiums: career.podiums,
                                                      media: media, isEngine: isEngine)
                                    .frame(height: 54)
                                    .mask {
                                        LinearGradient(stops: [.init(color: .clear, location: 0),
                                                               .init(color: .white, location: 0.12),
                                                               .init(color: .white, location: 0.88),
                                                               .init(color: .clear, location: 1)],
                                                       startPoint: .leading, endPoint: .trailing)
                                    }
                                    .overlay {
                                        Capsule()
                                            .fill(.white.opacity(selection == nil ? 0.38 : 0.92))
                                            .frame(width: 1.5, height: 26)
                                            .offset(y: -2)
                                            .allowsHitTesting(false)
                                    }
                                timelineYears(first: first, last: last, center: start,
                                              slot: slot, available: career.years)
                                    .frame(height: 14)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if dragOrigin == nil {
                                    let current = motion?.position(at: .now) ?? position ?? initial
                                    position = current
                                    motion = nil
                                    dragOrigin = current
                                }
                                let origin = dragOrigin ?? initial
                                let moved = first != last && abs(value.translation.width) >= 3
                                let raw = moved ? origin - Double(value.translation.width / slot) : origin
                                if moved { position = raw }
                                let edge = clamp(raw, first: first, last: last)
                                guard moved else { return }
                                let candidate = year(at: edge, first: first, last: last)
                                guard hovered != candidate else { return }
                                hovered = candidate
                                if career.years.contains(candidate) { select(candidate, pulse: true) }
                            }
                            .onEnded { value in
                                let origin = dragOrigin ?? initial
                                let moved = first != last && abs(value.translation.width) >= 3
                                let raw = moved ? origin - Double(value.translation.width / slot) : position ?? origin
                                let edge = clamp(raw, first: first, last: last)
                                let projectedTravel = value.translation.width - value.predictedEndTranslation.width
                                let prediction = Double(projectedTravel / slot)
                                let momentum = moved && raw == edge
                                    ? min(5, max(-5, prediction * 0.65)) : 0
                                let isThrow = moved && raw == edge && abs(projectedTravel) >= 44
                                let projected = isThrow ? career.landing(for: raw + momentum, from: edge) : raw + momentum
                                let targetEdge = clamp(projected, first: first, last: last)
                                let offset = Double((value.location.x - geometry.size.width / 2) / slot)
                                let releasedOnGap = moved && !career.years.contains(year(at: edge, first: first, last: last))
                                let landing = releasedOnGap && !isThrow ? edge : targetEdge
                                let focus = moved ? landing : edge + offset
                                let bounds = (Double(first) - 0.5)...(Double(last) + 0.5)
                                if !moved && !bounds.contains(focus) {
                                    dragOrigin = nil
                                    hovered = nil
                                    settle(from: raw, projected: raw, edge: edge, target: edge,
                                           count: count, year: selection, pulse: false)
                                    return
                                }
                                let candidate = year(at: focus, first: first, last: last)
                                let onGap = !career.years.contains(candidate)
                                let nearest = career.years.min { left, right in
                                    let a = abs(Double(left) - focus), b = abs(Double(right) - focus)
                                    if a != b { return a < b }
                                    return value.translation.width > 0 ? left < right : left > right
                                } ?? first
                                let target = Double(nearest)
                                dragOrigin = nil
                                hovered = nil
                                settle(from: raw, projected: releasedOnGap && !isThrow && raw == edge ? edge : projected,
                                       edge: landing, target: target,
                                       count: count, year: nearest, pulse: !onGap)
                            })
                    }
                    .frame(height: 70)
                }
                .opacity(selection == nil ? 0.42 : 1)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: selection == nil)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Saisons disputées")
                .accessibilityValue(selection.map { String($0) } ?? "Total")
                .accessibilityAdjustableAction { direction in
                    let next: Int?
                    switch direction {
                    case .increment: next = selection.flatMap { current in career.years.first { $0 > current } }
                    case .decrement: next = selection.map { current in career.years.last { $0 < current } ?? current } ?? last
                    @unknown default: return
                    }
                    motion = nil
                    select(next, pulse: true)
                    if let next { position = Double(next) }
                }
                Button {
                    if let motion { position = motion.recoil?.end ?? motion.outgoing.end }
                    motion = nil
                    select(nil, pulse: true)
                } label: {
                    Text("Total")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(.white.opacity(selection == nil ? 0.15 : 0), in: Capsule())
                        .modifier(HomeGlass(radius: 17))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == nil ? .isSelected : [])
            }
            .task(id: motion?.outgoing.startedAt) {
                guard let motion else { return }
                do { try await Task.sleep(for: .seconds(max(0, motion.finish.timeIntervalSinceNow))) }
                catch { return }
                guard !Task.isCancelled, self.motion?.outgoing.startedAt == motion.outgoing.startedAt else { return }
                position = motion.recoil?.end ?? motion.outgoing.end
                select(motion.year, pulse: motion.pulse)
                self.motion = nil
            }
        }
    }

    private func timelineYears(first: Int, last: Int, center: Double, slot: CGFloat, available: [Int]) -> some View {
        Canvas { context, size in
            let focused = hovered ?? selection
            var bounds: [CGRect] = []
            for year in first == last ? [first] : [first, last] {
                let colour: Color = year == focused ? .primary : .secondary
                let label = context.resolve(Text(String(year)).font(.caption2.monospacedDigit()).foregroundColor(colour))
                let width = label.measure(in: size).width
                let middle = size.width / 2 + CGFloat(Double(year) - center) * slot
                let x = max(width / 2, min(size.width - width / 2, middle))
                context.draw(label, at: CGPoint(x: x, y: size.height / 2))
                bounds.append(CGRect(x: x - width / 2 - 3, y: 0, width: width + 6, height: size.height))
            }
            if let focused, focused != first, focused != last {
                let colour: Color = available.contains(focused) ? .primary : .secondary
                let label = context.resolve(Text(String(focused)).font(.caption2.monospacedDigit()).foregroundColor(colour))
                let width = label.measure(in: size).width
                let frame = CGRect(x: (size.width - width) / 2, y: 0, width: width, height: size.height)
                if !bounds.contains(where: { $0.intersects(frame) }) {
                    context.draw(label, at: CGPoint(x: frame.midX, y: size.height / 2))
                }
            }
        }
    }

    private func settle(from raw: Double, projected: Double, edge: Double, target: Double,
                        count: Int, year: Int?, pulse: Bool) {
        let now = Date.now
        if reduceMotion || (abs(projected - raw) < 0.02 && abs(target - raw) < 0.02) {
            motion = nil
            position = target
            select(year, pulse: pulse)
            return
        }
        if raw != edge && raw == projected {
            let rebound = Pan(startedAt: now, start: raw, end: edge, duration: 0.32,
                              elasticLength: Double(count))
            let snap = target == edge ? nil : Pan(startedAt: now.addingTimeInterval(0.32),
                                                  start: edge, end: target, duration: 0.17)
            motion = Coast(outgoing: rebound, recoil: snap, year: year, pulse: pulse)
        } else if projected != edge {
            let stretch = edge + min(0.85, max(-0.85, (projected - edge) * 0.55))
            let duration = min(0.44, max(0.12, abs(stretch - raw) * 0.13))
            let outgoing = Pan(startedAt: now, start: raw, end: stretch, duration: duration)
            let recoil = Pan(startedAt: now.addingTimeInterval(duration), start: stretch, end: target, duration: 0.32)
            motion = Coast(outgoing: outgoing, recoil: recoil, year: year, pulse: pulse)
        } else {
            let duration = min(0.60, max(0.16, abs(target - raw) * 0.14))
            motion = Coast(outgoing: Pan(startedAt: now, start: raw, end: target, duration: duration),
                           recoil: nil, year: year, pulse: pulse)
        }
    }

    private func year(at position: Double, first: Int, last: Int) -> Int {
        min(last, max(first, Int(position.rounded())))
    }

    private func clamp(_ start: Double, first: Int, last: Int) -> Double {
        min(Double(last), max(Double(first), start))
    }

    private func select(_ year: Int?, pulse: Bool) {
        guard selection != year else { return }
        if pulse { HomeHaptics.tick() }
        selection = year
    }
}

struct HomeDriverCareerTicks: View {
    let center: Double
    let count: Int
    let first: Int
    let last: Int
    let available: Set<Int>
    let grandsPrix: [Int: Int]
    let changes: [Int: [String]]
    let podiums: [Int: Int]
    let media: HomeDriverMedia
    let isEngine: Bool

    var body: some View {
        Canvas { context, size in
            let slot = (size.width - 2) / CGFloat(count)
            let baseline = size.height / 2 + 6
            let start = center - Double(count - 1) / 2
            let from = max(first, Int(start.rounded(.down)))
            let to = min(last, Int((start + Double(count)).rounded(.up)) - 1)
            guard slot > 0, from <= to else { return }
            for year in from...to {
                let left = 1 + CGFloat(Double(year) - start) * slot
                let raced = available.contains(year)
                let colour = Color.white.opacity(raced ? 0.59 : 0.19)
                let height: CGFloat = 16
                let boundary = CGRect(x: left - 0.75, y: baseline - height, width: 1.5, height: height)
                context.fill(Path(roundedRect: boundary, cornerRadius: 0.75), with: .color(colour))
                if year == last {
                    let end = CGRect(x: left + slot - 0.75, y: baseline - 16, width: 1.5, height: 16)
                    context.fill(Path(roundedRect: end, cornerRadius: 0.75), with: .color(colour))
                }
                let races = grandsPrix[year] ?? 0
                if races > 0 {
                    let step = slot / CGFloat(races + 1)
                    for race in 1...races {
                        let x = left + CGFloat(race) * step
                        let rect = CGRect(x: x - 0.4, y: baseline - 7, width: min(0.85, step * 0.7), height: 7)
                        context.fill(Path(rect), with: .color(colour.opacity(0.68)))
                    }
                }
                let teams = changes[year] ?? []
                let rank = podiums[year]
                let pitch = min(17, max(3, (slot - 2) / CGFloat(max(1, teams.count))))
                let center = left + slot / 2
                let origin = center - CGFloat(teams.count - 1) * pitch / 2
                for (index, team) in teams.enumerated() {
                    let point = CGPoint(x: origin + CGFloat(index) * pitch, y: 9)
                    if let asset = (isEngine ? media.engineLogos?[team] : nil) ?? media.teamLogos?[team],
                       let logo = asset.image {
                        let scale = min((pitch - 1) / max(1, logo.size.width), 13 / max(1, logo.size.height))
                        let width = logo.size.width * scale, height = logo.size.height * scale
                        let rect = CGRect(x: point.x - width / 2, y: point.y - height / 2,
                                          width: width, height: height)
                        let image = Image(uiImage: logo)
                        if let glow = asset.glow {
                            context.drawLayer { layer in
                                layer.addFilter(.shadow(color: glow.opacity(0.82), radius: 1.4, x: 0, y: 0))
                                layer.draw(image, in: rect)
                            }
                        } else {
                            context.draw(image, in: rect)
                        }
                    } else {
                        let side = min(11, pitch - 1)
                        let flag = context.resolve(Image(systemName: "flag.checkered").symbolRenderingMode(.monochrome))
                        context.draw(flag, in: CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side))
                    }
                }
                if let rank {
                    let colour: Color = rank == 1 ? .yellow : rank == 2 ? Color(white: 0.80)
                        : Color(red: 0.85, green: 0.55, blue: 0.32)
                    let point = CGPoint(x: center, y: baseline + 12)
                    var trophy = context.resolve(Image(systemName: "trophy.fill").symbolRenderingMode(.monochrome))
                    trophy.shading = .color(colour)
                    let side = min(13, slot - 2)
                    context.draw(trophy, in: CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side))
                }
            }
        }
        .clipped()
    }
}
