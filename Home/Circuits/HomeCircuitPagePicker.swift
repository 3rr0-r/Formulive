import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeCircuitPagePicker: View {
    let selected: HomeCircuitDetailPage
    let select: (HomeCircuitDetailPage) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var highlightUntil: Date?
    @State private var lastInteraction = Date.now
    @State private var dotsDimmed = false
    @State private var frame = CGRect.zero
    @GestureState private var scrubbing = false
    @GestureState private var menuSelection: HomeCircuitDetailPage?

    private let slot: CGFloat = 14
    private var metrics = HomeCircuitPagePickerMetrics()
    private let compactPadding: CGFloat = 10
    private let menuWidth: CGFloat = 250
    private let menuRowHeight: CGFloat = 40
    private var menuHeight: CGFloat { CGFloat(HomeCircuitDetailPage.allCases.count) * menuRowHeight + 25 }
    private let margin: CGFloat = 16
    private let menuBottomInset: CGFloat = 23

    private var compactWidth: CGFloat {
        slot * CGFloat(HomeCircuitDetailPage.allCases.count) + 2 * compactPadding
    }

    private var showsGlass: Bool { expanded || scrubbing || highlightUntil != nil }

    var body: some View {
        GeometryReader { geometry in
            picker(in: geometry.size)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        .onChange(of: selected) { highlight() }
        .task(id: highlightUntil) { await fadeAtRest() }
        .task(id: lastInteraction) { await dimDotsAtRest() }
        .onChange(of: scrubbing) {
            if !scrubbing { registerInteraction() }
        }
    }

    private func picker(in size: CGSize) -> some View {
        let expandedWidth = min(menuWidth, max(compactWidth, size.width - 2 * margin))
        let width = expanded ? expandedWidth : compactWidth + metrics.height
        let height = expanded ? menuHeight : metrics.height * 2
        // Pastilles centrées sur l'écran entier (barre latérale comprise), pas sur la seule zone de contenu.
        let screenWidth = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first?.coordinateSpace.bounds.width ?? 0
        let centred = screenWidth > 0 ? screenWidth / 2 - frame.minX : size.width / 2
        let x = expanded ? margin + width / 2 : min(max(centred, width / 2), max(width / 2, size.width - width / 2))
        let centerInset = expanded ? menuBottomInset + height / 2 : metrics.compactCenterInset
        let y = size.height - centerInset
        return ZStack {
            if expanded {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { setExpanded(false) }
                    .accessibilityHidden(true)
            }
            surface(width: width, height: height)
                .position(x: x, y: y)
        }
    }

    private func surface(width: CGFloat, height: CGFloat) -> some View {
        let radius = expanded ? 33 : height / 2
        return ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(.black.opacity(0.68))
                .frame(width: width, height: height)
                .modifier(HomeGlass(radius: radius))
                .opacity(showsGlass ? 1 : 0)
                .animation(.easeInOut(duration: 0.18), value: showsGlass)
                .allowsHitTesting(false)
            if expanded {
                pageList(width: width - 20)
                    .frame(width: width, height: height)
                    .accessibilityAction(.escape) { setExpanded(false) }
                    .transition(.opacity)
            } else {
                dots(width: width, height: height)
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: height)
    }

    private func dots(width: CGFloat, height: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(HomeCircuitDetailPage.allCases, id: \.self) { page in
                dot(page).frame(width: slot, height: metrics.height)
            }
        }
        .animation(nil, value: selected)
        .opacity(dotsDimmed && !scrubbing ? 0.50 : 1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: dotsDimmed && !scrubbing)
        .frame(width: width, height: height)
        .contentShape(Capsule())
        .gesture(dotGesture(width: width))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Vues du Grand Prix")
        .accessibilityValue(Text(selected.title))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { setExpanded(true) }
    }

    private func dotGesture(width: CGFloat) -> some Gesture {
        let pages = HomeCircuitDetailPage.allCases
        let firstSlot = (width - slot * CGFloat(pages.count)) / 2
        func page(at x: CGFloat) -> HomeCircuitDetailPage {
            let index = Int(floor((x - firstSlot) / slot))
            return pages[min(pages.count - 1, max(0, index))]
        }
        func isHorizontal(_ value: DragGesture.Value) -> Bool {
            abs(value.translation.width) >= 3 && abs(value.translation.width) >= abs(value.translation.height)
        }
        return DragGesture(minimumDistance: 0)
            .updating($scrubbing) { value, active, _ in
                if isHorizontal(value) { active = true }
            }
            .onChanged { value in
                if scrubbing || isHorizontal(value) { select(page(at: value.location.x)) }
            }
            .onEnded { value in
                if scrubbing || isHorizontal(value) {
                    select(page(at: value.location.x))
                    highlight()
                } else if hypot(value.translation.width, value.translation.height) < 6 {
                    setExpanded(true)
                }
            }
    }

    private func pageList(width: CGFloat) -> some View {
        let pages = HomeCircuitDetailPage.allCases
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(pages, id: \.self) { page in
                pageRow(page)
                    .frame(width: width)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(page == selected ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { choose(page) }
            }
        }
        .background(alignment: .topLeading) {
            Capsule()
                .fill(.white.opacity(0.13))
                .frame(height: menuRowHeight)
                .offset(y: CGFloat((menuSelection ?? selected).rawValue) * menuRowHeight)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: menuSelection)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .updating($menuSelection) { value, selection, _ in
                selection = menuPage(at: value.location, width: width)
            }
            .onEnded { value in
                if let page = menuPage(at: value.location, width: width) { choose(page) }
            })
        .onChange(of: menuSelection) { previous, current in
            if let previous, let current, previous != current { HomeHaptics.tick() }
        }
    }

    private func menuPage(at point: CGPoint, width: CGFloat) -> HomeCircuitDetailPage? {
        guard point.x >= 0, point.x <= width, point.y >= 0 else { return nil }
        return HomeCircuitDetailPage(rawValue: Int(point.y / menuRowHeight))
    }

    private func choose(_ page: HomeCircuitDetailPage) {
        setExpanded(false, feedback: page == selected)
        select(page)
    }

    private func pageRow(_ page: HomeCircuitDetailPage) -> some View {
        HStack(spacing: 9) {
            Image(systemName: page.icon)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(page.title)
                .font(.subheadline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            dot(page)
                .frame(width: 10)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .frame(height: menuRowHeight)
    }

    private func dot(_ page: HomeCircuitDetailPage) -> some View {
        Circle()
            .fill(.white.opacity(page == selected ? 1 : 0.34))
            .frame(width: page == selected ? 7 : 5, height: page == selected ? 7 : 5)
    }

    private func setExpanded(_ value: Bool, feedback: Bool = true) {
        guard value != expanded else { return }
        if feedback { HomeHaptics.navigation() }
        let revealDelay = value && !showsGlass ? 0.12 : 0
        highlight()
        let motion = Animation.spring(response: 0.36, dampingFraction: 0.84).delay(revealDelay)
        withAnimation(reduceMotion ? nil : motion) { expanded = value }
    }

    private func highlight() {
        registerInteraction()
        highlightUntil = lastInteraction.addingTimeInterval(1.25)
    }

    private func registerInteraction() {
        lastInteraction = .now
        dotsDimmed = false
    }

    private func dimDotsAtRest() async {
        let interaction = lastInteraction
        let deadline = interaction.addingTimeInterval(5)
        do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
        catch { return }
        if !Task.isCancelled, lastInteraction == interaction { dotsDimmed = true }
    }

    private func fadeAtRest() async {
        guard let deadline = highlightUntil else { return }
        do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
        catch { return }
        if !Task.isCancelled, highlightUntil == deadline { highlightUntil = nil }
    }
}

struct HomeLapInspectorContent: Equatable {
    enum Axis: Hashable { case time, duration }

    struct Reading: Identifiable, Equatable {
        let id: String
        let value: String
    }

    struct Driver: Identifiable, Equatable {
        let id: Int
        let code: String
        let duration: Double
        let colour: String?
    }

    let axis: Axis
    let title: String
    var flag: CircuitRaceFlag? = nil
    var flagTitle: String? = nil
    var readings: [Reading] = []
    var drivers: [Driver] = []
    var closing = false

    var icon: String { axis == .time ? "clock" : "stopwatch" }
    var width: CGFloat { axis == .time ? 174 : 256 }
    var height: CGFloat {
        if axis == .time { return 173 }
        let rows = max(1, (drivers.count + 3) / 4)
        return 58 + CGFloat(rows) * 31
    }
}

struct HomeLapInspectorBubble: View {
    let content: HomeLapInspectorContent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false
    @State private var expanded = false

    var body: some View {
        let open = reduceMotion ? !content.closing : expanded
        ZStack(alignment: .topLeading) {
            details
                .frame(width: content.width, height: content.height, alignment: .topLeading)
                .opacity(open ? 1 : 0)
                .accessibilityHidden(!open)
            Image(systemName: content.icon)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .opacity(open ? 0 : 1)
        }
        .frame(width: open ? content.width : 44, height: open ? content.height : 44, alignment: .topLeading)
        .clipped()
        .modifier(HomeGlass(radius: open ? 18 : 22))
        .offset(x: arrived || reduceMotion ? 0 : 80, y: arrived || reduceMotion ? 0 : -150)
        .opacity(reduceMotion && content.closing ? 0 : 1)
        .animation(.easeOut(duration: 0.18), value: reduceMotion && content.closing)
        .task(id: content.closing) { await animateBubble() }
    }

    private func animateBubble() async {
        guard !reduceMotion else { return }
        do {
            if content.closing {
                withAnimation(.easeInOut(duration: 0.20)) { expanded = false }
                try await Task.sleep(for: .milliseconds(200))
                withAnimation(.easeIn(duration: 0.22)) { arrived = false }
            } else {
                try await Task.sleep(for: .milliseconds(16))
                withAnimation(.easeOut(duration: 0.22)) { arrived = true }
                try await Task.sleep(for: .milliseconds(130))
                withAnimation(.spring(response: 0.31, dampingFraction: 0.84)) { expanded = true }
            }
        } catch { return }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(content.title, systemImage: content.icon)
                .font(.subheadline.weight(.semibold)).monospacedDigit()
            if let flagTitle = content.flagTitle {
                Label(flagTitle, systemImage: "flag.fill")
                    .foregroundStyle(content.flag?.colour ?? .secondary)
            }
            ForEach(content.readings) { reading in
                HStack(spacing: 8) {
                    Text(reading.id).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(reading.value).monospacedDigit()
                }
            }
            if content.axis == .duration {
                Text(content.drivers.isEmpty ? "Aucun chrono à ± 0,25 s" : "Pilotes à ± 0,25 s")
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 3) {
                    ForEach(content.drivers) { driver in
                        VStack(spacing: 1) {
                            Text(driver.code).fontWeight(.semibold)
                                .foregroundStyle(HomeLapTimesChart.teamColour(driver.colour) ?? .white)
                            Text(HomeSessionArchive.formatted(driver.duration)).monospacedDigit()
                        }
                        .frame(height: 28)
                    }
                }
            }
        }
        .font(.caption2)
        .padding(11)
    }
}
