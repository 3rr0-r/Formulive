import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeRollingNumber: View {
    let value: Double?
    var step = 1.0
    var alignment: Alignment = .leading
    var format: (Double?) -> String = {
        $0?.formatted(.number.precision(.fractionLength(0...3))) ?? "—"
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var change: Change?

    private struct Change {
        static let duration = 0.55
        let from: Double
        let to: Double
        let began: Date
        let increment: Double

        func value(at date: Date) -> Double {
            let fraction = min(1, max(0, date.timeIntervalSince(began) / Self.duration))
            return from + (to - from) * fraction
        }
    }

    var body: some View {
        ZStack(alignment: alignment) {
            label(value)
            if let change {
                label(change.from)
            }
        }
        .hidden()
        .overlay {
            if let change {
                GeometryReader { geometry in
                    SwiftUI.TimelineView(.animation) { timeline in
                        let exact = change.value(at: timeline.date)
                        let dir = change.to >= change.from ? 1.0 : -1.0
                        let increment = change.increment
                        let distance = abs(exact - change.from) / increment
                        let index = floor(distance)
                        let phase = distance - index
                        let offset = dir * index * increment
                        let current = index == 0 ? change.from : ((change.from + offset) / step).rounded() * step
                        let proposed = current + dir * increment
                        let next = dir > 0 ? min(change.to, proposed) : max(change.to, proposed)
                        let fraction = min(1, phase * increment / max(abs(next - current), step * 0.0001))
                        let travel = geometry.size.height * CGFloat(dir)
                        ZStack(alignment: alignment) {
                            label(current)
                                .offset(y: -travel * CGFloat(fraction))
                            if current != next {
                                label(next)
                                    .offset(y: travel * CGFloat(1 - fraction))
                            }
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: alignment)
                        .clipped()
                    }
                }
            } else {
                label(value)
                    .frame(maxWidth: .infinity, alignment: alignment)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(format(value))
        .onChange(of: value) { old, new in
            guard !reduceMotion, let old, let new, old.isFinite, new.isFinite, step > 0,
                  format(old) != format(new) else { change = nil; return }
            let now = Date.now
            let visible = change?.value(at: now) ?? old
            let from = (visible / step).rounded() * step
            // Keep large deltas readable within the same duration by rolling through evenly spaced values.
            let units = abs(new - from) / step
            let increment = max(1, ceil(units / 12)) * step
            change = Change(from: from, to: new, began: now, increment: increment)
        }
        .task(id: change?.began) {
            guard let began = change?.began else { return }
            do { try await Task.sleep(for: .seconds(Change.duration)) } catch { return }
            if change?.began == began { change = nil }
        }
    }

    private func label(_ number: Double?) -> some View {
        Text(verbatim: format(number))
            .lineLimit(1)
            .minimumScaleFactor(0.45)
    }
}

struct HomeDriverVersusValuesLayout: Layout {
    private let gap: CGFloat = 6

    private func columns(for width: CGFloat, subviews: Subviews) -> (left: CGFloat, right: CGFloat) {
        let available = max(0, width - gap)
        let preferredLeft = subviews[0].sizeThatFits(.unspecified).width
        let preferredRight = subviews[1].sizeThatFits(.unspecified).width
        let remaining = available - preferredLeft
        let right = min(preferredRight, max(available * 0.48, remaining))
        return (available - right, right)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = proposal.width ?? (subviews[0].sizeThatFits(.unspecified).width
            + gap + subviews[1].sizeThatFits(.unspecified).width)
        let columns = columns(for: width, subviews: subviews)
        let left = subviews[0].sizeThatFits(ProposedViewSize(width: columns.left, height: proposal.height))
        let right = subviews[1].sizeThatFits(ProposedViewSize(width: columns.right, height: proposal.height))
        return CGSize(width: width, height: max(left.height, right.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let columns = columns(for: bounds.width, subviews: subviews)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading,
                          proposal: ProposedViewSize(width: columns.left, height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.maxY), anchor: .bottomTrailing,
                          proposal: ProposedViewSize(width: columns.right, height: bounds.height))
    }
}

struct HomeDriverTileValueLayout: Layout {
    let minimumHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        return CGSize(width: proposal.width ?? sizes.map(\.width).max() ?? 0,
                      height: max(minimumHeight, sizes.map(\.height).reduce(0, +)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let column = ProposedViewSize(width: bounds.width, height: nil)
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: column)
        if subviews.count > 1 {
            subviews.last?.place(at: CGPoint(x: bounds.minX, y: bounds.maxY),
                                 anchor: .bottomLeading, proposal: column)
        }
    }
}

struct HomeDriverDuelRow: View {
    let duel: HomeDriverSportingHistory.Duel
    let openDriver: (String) -> Void
    var linksEnabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if linksEnabled {
                Button { openDriver(duel.id) } label: {
                    Text(verbatim: duel.name).font(.subheadline)
                }
                .buttonStyle(.plain)
            } else {
                Text(verbatim: duel.name).font(.subheadline)
            }
            LabeledContent("Qualifications") { score(duel.qualifying) }
            LabeledContent("Courses") { score(duel.race) }
        }
    }

    @ViewBuilder
    private func score(_ score: HomeDriverSportingHistory.Score) -> some View {
        if score.ahead + score.behind + score.tied == 0 {
            Text("—")
        } else {
            HStack(spacing: 4) {
                HomeRollingNumber(value: Double(score.ahead), alignment: .trailing).fontWeight(.bold)
                    .foregroundStyle(score.ahead > score.behind ? Color.red : Color.primary)
                Text("–")
                HomeRollingNumber(value: Double(score.behind))
                    .foregroundStyle(score.behind > score.ahead ? Color.red : Color.primary)
                if score.tied > 0 {
                    Text("· \(score.tied) égal.").foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            .accessibilityLabel("Pilote sélectionné \(score.ahead), coéquipier \(score.behind), égalités \(score.tied)")
        }
    }
}

typealias HomePanelDrag = AnyGesture<DragGesture.Value>

struct HomeDriverMetricSheet<Content: View>: View {
    let close: () -> Void
    @ViewBuilder let content: (HomePanelDrag, HomePanelDrag, Binding<Bool>, @escaping () -> Void) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appBottomMenuBottomSpace) private var menuBottomSpace
    @State private var expanded = false
    @State private var offset: CGFloat = 0
    @State private var atTop = true
    @State private var dragging: Bool?
    @State private var entered = false
    @State private var closing = false

    var body: some View {
        GeometryReader { geometry in
            let full = geometry.size.height
            let half = full * 0.5
            let height = expanded ? full : half
            let visibleHeight = max(1, min(full, height - offset))
            let expansion = min(1, max(0, (visibleHeight - half) / max(1, half)))
            let dragOffset = max(0, offset - height + 1)
            let exitDistance = visibleHeight + max(geometry.safeAreaInsets.bottom, menuBottomSpace) + 48
            let panelY = entered ? dragOffset : max(dragOffset, exitDistance)
            let headerDrag = drag(full: full, fromScroll: false)
            let scrollDrag = drag(full: full, fromScroll: true)
            ZStack(alignment: .bottom) {
                Color.black.opacity(entered ? 0.42 - 0.30 * expansion : 0)
                    .ignoresSafeArea()
                    .onTapGesture { dismiss() }
                    .accessibilityHidden(true)

                VStack(spacing: 0) {
                    Capsule()
                        .fill(.secondary.opacity(0.6))
                        .frame(width: 36, height: 5)
                        .frame(maxWidth: .infinity)
                        .frame(height: 16)
                        .contentShape(Rectangle())
                        .gesture(headerDrag)
                        .accessibilityHidden(true)
                    content(headerDrag, scrollDrag, $atTop, { dismiss() })
                        .safeAreaPadding(.bottom, max(4, menuBottomSpace))
                }
                .frame(maxWidth: .infinity)
                .frame(height: visibleHeight, alignment: .top)
                .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                // Keep the same glass surface attached to the panel at either height.
                .modifier(HomeGlass(radius: 30))
                .offset(y: panelY)
                .accessibilityAction(.escape) { dismiss() }
                .accessibilityAction(named: Text(expanded ? "Réduire" : "Agrandir")) {
                    withAnimation(animation) { expanded.toggle() }
                }
                .accessibilityAction(named: Text("Fermer")) { dismiss() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(entered && !closing)
        .task {
            if !reduceMotion {
                do { try await Task.sleep(for: .milliseconds(20)) }
                catch { return }
            }
            guard !Task.isCancelled, !entered, !closing else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.30)) { entered = true }
        }
    }

    private var animation: Animation? {
        reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.88)
    }

    private func dismiss() {
        guard !closing else { return }
        guard !reduceMotion else { close(); return }
        closing = true
        withAnimation(.easeIn(duration: 0.26), completionCriteria: .logicallyComplete) {
            entered = false
        } completion: {
            close()
        }
    }

    private func drag(full: CGFloat, fromScroll: Bool) -> HomePanelDrag {
        AnyGesture(DragGesture(minimumDistance: 8, coordinateSpace: .global).onChanged { value in
            if dragging == nil {
                let y = value.translation.height
                guard abs(y) > abs(value.translation.width) else { return }
                dragging = !fromScroll || (expanded && atTop && y > 0)
            }
            if dragging == true { offset = value.translation.height }
        }.onEnded { value in
            defer { dragging = nil }
            guard dragging == true else { return }
            let rest = expanded ? full : full * 0.5
            let momentum = value.predictedEndTranslation.height - value.translation.height
            let releaseHeight = min(full, max(0, rest - value.translation.height))
            let landing = releaseHeight - momentum
            if landing < full * 0.25 {
                dismiss()
                return
            }
            withAnimation(animation) {
                offset = 0
                expanded = landing > full * 0.75
            }
        })
    }
}
