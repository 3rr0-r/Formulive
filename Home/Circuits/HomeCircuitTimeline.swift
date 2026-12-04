import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

// MARK: - Frise des circuits
// Adaptée de la frise TechnicalView, avec la sélection locale des circuits.
nonisolated enum HomeCircuitTimelineMetrics {
    static let tickPitch: CGFloat = 12
    static let minorBarsBetweenEvents = 5
    static let waveRadius: CGFloat = 64
    static var eventPitch: CGFloat { tickPitch * CGFloat(minorBarsBetweenEvents + 1) }
}

nonisolated struct HomeCircuitTimelineSnap: ScrollTargetBehavior {
    let count: Int
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let pitch = HomeCircuitTimelineMetrics.eventPitch
        target.rect.origin.y = min(CGFloat(max(0, count - 1)) * pitch,
                                   max(0, (target.rect.origin.y / pitch).rounded() * pitch))
    }
}
nonisolated struct HomeCircuitTimelineTouchTarget: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.midY - 22, width: rect.width, height: 44))
    }
}
nonisolated struct HomeCircuitTimelineInteractionArea: Shape {
    let height: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(rect.height, height)))
    }
}
@MainActor struct HomeCircuitTimeline: View {
    let events: [FormuliveHomeCircuit]
    @Binding var selection: String?
    let restingHeight: CGFloat
    let onScrollPositionChanged: (CGFloat?) -> Void
    let onTap: () -> Void

    @State private var scrollOffset: CGFloat = 0
    @State private var userScrolling = false
    @State private var isCondensed = true
    @State private var collapseTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var scrollPosition: CGFloat {
        min(CGFloat(max(0, events.count - 1)),
            max(0, scrollOffset / HomeCircuitTimelineMetrics.eventPitch))
    }

    private var previewIndex: Int { Int(scrollPosition.rounded()) }

    private var previewID: String? {
        if userScrolling, events.indices.contains(previewIndex) { return events[previewIndex].id }
        return selection
    }

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            let restingHeight = min(height, self.restingHeight)
            let focusY = restingHeight / 2
            let halfTick = HomeCircuitTimelineMetrics.tickPitch / 2
            let anchor = UnitPoint(x: 0, y: max(0, min(1, (focusY - halfTick) / max(1, height - halfTick * 2))))
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: max(0, focusY - halfTick))
                        ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                            entry(event, focusY: focusY, onSelect: onTap)
                                .id(event.id)
                            if index < events.count - 1 {
                                ForEach(0..<HomeCircuitTimelineMetrics.minorBarsBetweenEvents, id: \.self) { _ in
                                    tick(major: false, focusY: focusY)
                                        .frame(height: HomeCircuitTimelineMetrics.tickPitch)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        Color.clear.frame(height: max(0, height - focusY - halfTick))
                    }
                }
                .frame(width: 44)
                .contentShape(HomeCircuitTimelineInteractionArea(
                    height: isCondensed ? restingHeight : height
                ))
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(HomeCircuitTimelineSnap(count: events.count))
                .coordinateSpace(name: "home-circuit-timeline-wave")
                .onScrollGeometryChange(for: CGFloat.self) {
                    $0.contentOffset.y + $0.contentInsets.top
                } action: { _, value in
                    let previous = previewIndex
                    scrollOffset = value
                    if userScrolling {
                        if previewIndex != previous { HomeHaptics.tick() }
                        onScrollPositionChanged(scrollPosition)
                    }
                }
                .onScrollPhaseChange { _, phase in
                    let dragging = phase == .tracking || phase == .interacting
                    if dragging, !userScrolling {
                        userScrolling = true
                        onScrollPositionChanged(scrollPosition)
                        collapseTask?.cancel()
                        collapseTask = nil
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { isCondensed = false }
                    }
                    if phase == .idle, userScrolling {
                        userScrolling = false
                        if events.indices.contains(previewIndex) { selection = events[previewIndex].id }
                        onScrollPositionChanged(nil)
                    }
                    if phase == .decelerating || phase == .idle { scheduleCollapse() }
                }
                .task(id: events.map(\.id)) {
                    guard let selection else { return }
                    await Task.yield()
                    // A reload while the user drags must not pull the timeline back to the stale selection.
                    guard !Task.isCancelled, !userScrolling else { return }
                    if let index = events.firstIndex(where: { $0.id == selection }) {
                        scrollOffset = CGFloat(index) * HomeCircuitTimelineMetrics.eventPitch
                    }
                    proxy.scrollTo(selection, anchor: anchor)
                }
                .onChange(of: selection) { _, id in
                    guard let id, !userScrolling else { return }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                        proxy.scrollTo(id, anchor: anchor)
                    }
                }
                .onChange(of: height) {
                    if let selection, !userScrolling { proxy.scrollTo(selection, anchor: anchor) }
                }
            }
            .frame(width: geometry.size.width, alignment: .leading)
            .overlay(alignment: .topLeading) {
                labels(focusY: focusY, height: height, width: geometry.size.width)
                    .allowsHitTesting(false)
            }
            .mask {
                let feather = min(0.2, 12 / max(1, height))
                LinearGradient(stops: [.init(color: .clear, location: 0),
                    .init(color: .white, location: feather), .init(color: .white, location: 1 - feather),
                    .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
            }
            .mask {
                let reach = HomeCircuitTimelineMetrics.eventPitch + HomeCircuitTimelineMetrics.tickPitch * 1.5
                let feather = HomeCircuitTimelineMetrics.tickPitch * 1.5 / (reach * 2)
                ZStack {
                    Color.white.opacity(isCondensed ? 0 : 1)
                    LinearGradient(stops: [.init(color: .clear, location: 0),
                        .init(color: .white, location: feather),
                        .init(color: .white, location: 1 - feather),
                        .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                        .frame(height: reach * 2)
                        .position(x: geometry.size.width / 2, y: focusY)
                        .opacity(isCondensed ? 1 : 0)
                }
            }
            .mask(alignment: .top) {
                Rectangle()
                    .frame(height: isCondensed ? restingHeight : height)
            }
        }
        .onDisappear {
            collapseTask?.cancel()
            onScrollPositionChanged(nil)
        }
        .accessibilityLabel(Text("Frise des Grands Prix"))
        .accessibilityAdjustableAction { direction in
            guard !events.isEmpty else { return }
            let current = events.firstIndex { $0.id == selection } ?? 0
            let next = min(events.count - 1, max(0, current + (direction == .increment ? 1 : -1)))
            selection = events[next].id
        }
    }

    private func scheduleCollapse() {
        guard collapseTask == nil, !isCondensed else { return }
        collapseTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { isCondensed = true }
            collapseTask = nil
        }
    }

    private func tick(major: Bool, focusY: CGFloat) -> some View {
        return Capsule().fill(major ? Color.white : Color.white.opacity(0.48))
            .frame(width: major ? 17 : 10, height: major ? 2 : 1)
            .visualEffect { content, proxy in
                let distance = abs(proxy.frame(in: .named("home-circuit-timeline-wave")).midY - focusY)
                let normalized = min(1, distance / HomeCircuitTimelineMetrics.waveRadius)
                let wave = pow(cos(normalized * .pi / 2), 2)
                return content.scaleEffect(x: 1 + wave * (major ? 1.35 : 1.8), y: 1, anchor: .leading)
                    .opacity(Double(0.42 + wave * 0.58))
            }
    }
    private func labels(focusY: CGFloat, height: CGFloat, width: CGFloat) -> some View {
        return ZStack(alignment: .topLeading) {
            ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                let y = focusY + CGFloat(index) * HomeCircuitTimelineMetrics.eventPitch - scrollOffset
                let selected = previewID == event.id
                if y > -24 && y < height + 24 {
                    Text(String(event.shortCode.filter { $0.isLetter }.prefix(3)).uppercased())
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .tracking(0.7)
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .frame(width: max(1, width - 44), height: 24, alignment: .leading)
                    .position(x: 44 + max(1, width - 44) / 2, y: y)
                    .opacity(isCondensed && !selected ? 0 : 1)
                    .accessibilityHidden(true)
                }
            }
        }
    }
    private func entry(_ event: FormuliveHomeCircuit, focusY: CGFloat,
                       onSelect: @escaping () -> Void) -> some View {
        let selected = previewID == event.id
        let date = event.startsAt
        return Button(action: onSelect) {
            tick(major: true, focusY: focusY)
                .frame(width: 44, alignment: .leading)
            .frame(height: HomeCircuitTimelineMetrics.tickPitch)
            .contentShape(HomeCircuitTimelineTouchTarget())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(event.title)
        .accessibilityValue((selected ? "Sélectionné. " : "")
                            + (date?.formatted(.dateTime.day().month(.abbreviated).year()) ?? ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
