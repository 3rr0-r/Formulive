import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeDriverDashboardAnchor: Codable, Equatable, Sendable {
    let column: Int
    let y: CGFloat
}

struct HomeDriverDashboardSlot: LayoutValueKey {
    struct Value: Sendable {
        var span = 2
        var anchor: HomeDriverDashboardAnchor?
        var priority = false
        var closesGapBelow = false
    }
    static let defaultValue = Value()
}

struct HomeDriverDashboardLayout: Layout {
    let gap: CGFloat

    struct Cell {
        let index: Int
        let frame: CGRect
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        let cells = cells(in: width, subviews: subviews)
        return CGSize(width: width, height: cells.map(\.frame.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for cell in cells(in: bounds.width, subviews: subviews) {
            subviews[cell.index].place(at: CGPoint(x: bounds.minX + cell.frame.minX, y: bounds.minY + cell.frame.minY),
                                       anchor: .topLeading, proposal: ProposedViewSize(cell.frame.size))
        }
    }

    private func cells(in width: CGFloat, subviews: Subviews) -> [Cell] {
        let pitch = (width + gap) / 6
        var placed: [Cell] = []
        let preferred = subviews.indices.first { subviews[$0][HomeDriverDashboardSlot.self].priority }
        let order = preferred.map { index in [index] + subviews.indices.filter { $0 != index } }
            ?? Array(subviews.indices)
        for index in order {
            let slot = subviews[index][HomeDriverDashboardSlot.self]
            let lastColumn = 6 - slot.span
            let cellWidth = max(0, pitch * CGFloat(slot.span) - gap)
            let height = subviews[index].sizeThatFits(ProposedViewSize(width: cellWidth, height: nil)).height
            let top = slot.anchor?.y ?? 0
            let column = min(lastColumn, slot.anchor?.column ?? 0)
            let levels = Set([top] + placed.map { $0.frame.maxY + gap }.filter { $0 >= top }).sorted()
            var position: CGRect?
            for y in levels {
                let left = y == top ? column : 0
                position = (left...lastColumn).lazy.map { column in
                    CGRect(x: CGFloat(column) * pitch, y: y, width: cellWidth, height: height)
                }.first { frame in
                    !placed.contains { overlaps($0.frame, frame) }
                }
                if position != nil { break }
            }
            if let position { placed.append(Cell(index: index, frame: position)) }
        }
        // Read-mode charts are shorter than their editor cards. Remove that leftover empty band.
        let removableGaps = placed.compactMap { cell -> (edge: CGFloat, height: CGFloat)? in
            guard subviews[cell.index][HomeDriverDashboardSlot.self].closesGapBelow,
                  let nextY = placed.lazy.map(\.frame.minY).filter({ $0 >= cell.frame.maxY - 0.01 }).min() else { return nil }
            let extra = nextY - cell.frame.maxY - gap
            return extra > 0.01 ? (nextY, extra) : nil
        }
        // Match the heights of adjacent cards whenever the next card below leaves room.
        return placed.map { cell in
            let sameRow = placed.filter { abs($0.frame.minY - cell.frame.minY) < 0.01 }
            let rowBottom = sameRow.map(\.frame.maxY).max() ?? cell.frame.maxY
            let nextTop = placed.lazy.filter {
                $0.frame.minY > cell.frame.minY + 0.01
                    && $0.frame.minX < cell.frame.maxX && $0.frame.maxX > cell.frame.minX
            }.map { $0.frame.minY - gap }.min() ?? rowBottom
            var frame = cell.frame
            frame.size.height = max(frame.height, min(rowBottom, nextTop) - frame.minY)
            let removed = removableGaps.reduce(CGFloat.zero) { total, band in
                total + (frame.minY >= band.edge ? band.height : 0)
            }
            frame.origin.y -= removed
            return Cell(index: cell.index, frame: frame)
        }
    }

    private func overlaps(_ first: CGRect, _ second: CGRect) -> Bool {
        let inset = 0.01 - gap / 2
        return first.insetBy(dx: inset, dy: inset).intersects(second.insetBy(dx: inset, dy: inset))
    }
}

struct HomeDashboardEnterEditing: ViewModifier {
    let enabled: Bool
    let enter: () -> Void

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 1, maximumDistance: 16).onEnded { completed in
                    if completed && enabled { enter() }
                },
                including: enabled ? .all : .none
            )
    }
}

struct HomeDashboardAutofitButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .frame(width: 36, height: 36)
                .modifier(HomeGlass(radius: 18, clear: true))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Autofit")
        .accessibilityHint("Agrandit les bulles pour utiliser la place libre")
    }
}

struct HomeDashboardInteraction {
        let widget: HomeDriverWidget
        let frame: CGRect
        let resizing: Bool
        let growsLeft: Bool
        let initialDraft: [HomeDriverWidget]
        let anchors: [String: HomeDriverDashboardAnchor]
        let levels: [CGFloat]
        var destination: HomeDriverDashboardAnchor?
        var translation: CGSize = .zero
    }

enum HomeDashboardPlacement {
    static func height(_ halfRows: Int) -> CGFloat {
        CGFloat(halfRows) * 45 - 8
    }

    static func resizeOffset(for frame: CGRect, grid: CGRect) -> CGFloat {
        min(25, grid.maxX + 6 - frame.maxX)
    }

    static func autofit(_ cards: [HomeDriverWidget], frames: [String: CGRect],
                        grid: CGRect, gap: CGFloat) -> [HomeDriverWidget] {
        guard grid.width > 0 else { return cards }
        let pitch = (grid.width + gap) / 6
        var occupied = cards.compactMap { card in frames[card.key].map { (key: card.key, frame: $0) } }
        occupied.sort {
            if $0.frame.minY != $1.frame.minY { return $0.frame.minY < $1.frame.minY }
            return $0.frame.minX < $1.frame.minX
        }
        var dimensions: [String: (span: Int, height: Int)] = [:]
        let cardsByKey = Dictionary(lastWins: cards.map { ($0.key, $0) })
        let inset = 0.01 - gap / 2
        for index in occupied.indices {
            let cell = occupied[index]
            guard let card = cardsByKey[cell.key] else { continue }
            let column = Int(((cell.frame.minX - grid.minX) / pitch).rounded())
            let span = card.span
            let bottom = occupied.indices.lazy.filter { $0 != index }.map { occupied[$0].frame.maxY }.max()
                ?? cell.frame.maxY
            var best = cell.frame
            for wider in HomeDriverWidget.spans.reversed() where wider >= span {
                let left = max(0, column + span - wider)
                let right = min(column, 6 - wider)
                guard left <= right else { continue }
                for rows in (card.heightUnits...8).reversed() where wider > span || rows > card.heightUnits {
                    let newHeight = max(cell.frame.height, height(rows))
                    if newHeight > cell.frame.height && cell.frame.minY + newHeight > bottom + 0.01 { continue }
                    let newWidth = CGFloat(wider) * pitch - gap
                    guard newWidth * newHeight > best.width * best.height + 0.01 else { continue }
                    let candidates = (left...right).reversed().map {
                        CGRect(x: grid.minX + CGFloat($0) * pitch, y: cell.frame.minY,
                               width: newWidth, height: newHeight)
                    }
                    guard let fit = candidates.first(where: { frame in
                        !occupied.indices.contains { other in
                            other != index && occupied[other].frame.insetBy(dx: inset, dy: inset)
                                .intersects(frame.insetBy(dx: inset, dy: inset))
                        }
                    }) else { continue }
                    best = fit
                    dimensions[cell.key] = (wider, rows)
                }
            }
            occupied[index].frame = best
        }
        guard !dimensions.isEmpty else { return cards }
        let positions = Dictionary(lastWins: occupied.map { ($0.key, $0.frame) })
        return cards.map { original in
            guard let frame = positions[original.key] else { return original }
            var card = original
            if let dimensions = dimensions[card.key] {
                card.width = dimensions.span
                card.halfRows = dimensions.height
            }
            let column = Int(((frame.minX - grid.minX) / pitch).rounded())
            card.anchor = .init(column: max(0, min(6 - card.span, column)), y: max(0, frame.minY - grid.minY))
            return card
        }
    }

    private static func nearestHandle(at point: CGPoint, cards: [HomeDriverWidget],
                                      frames: [String: CGRect], grid: CGRect) -> (key: String, resize: Bool)? {
        var nearest: (key: String, resize: Bool, distance: CGFloat)?
        for widget in cards {
            guard let frame = frames[widget.key] else { continue }
            for resize in [false, true] {
                let target = CGRect(x: resize ? frame.maxX - 44 + resizeOffset(for: frame, grid: grid) : frame.minX - 12,
                                    y: resize ? frame.maxY - 32 : frame.minY - 25, width: 44, height: 44)
                guard target.contains(point) else { continue }
                let distance = hypot(point.x - target.midX, point.y - target.midY)
                if distance < (nearest?.distance ?? .infinity) { nearest = (widget.key, resize, distance) }
            }
        }
        return nearest.map { ($0.key, $0.resize) }
    }

    static func classify(_ point: CGPoint, editing: Bool, cards: [HomeDriverWidget],
                         frames: [String: CGRect], grid: CGRect) -> Bool? {
        if editing, let handle = nearestHandle(at: point, cards: cards, frames: frames, grid: grid) {
            return handle.resize ? true : nil
        }
        return cards.contains { frames[$0.key]?.contains(point) == true } ? false : nil
    }

    static func begin(at point: CGPoint, resizing: Bool, cards: [HomeDriverWidget],
                      frames: [String: CGRect], grid: CGRect, gap: CGFloat) -> HomeDashboardInteraction? {
        let key = resizing ? nearestHandle(at: point, cards: cards, frames: frames, grid: grid)?.key
            : cards.first(where: { frames[$0.key]?.contains(point) == true })?.key
        guard let key, let widget = cards.first(where: { $0.key == key }), let frame = frames[key] else { return nil }
        let pitch = (grid.width + gap) / 6
        guard grid.width > 0, pitch > 0 else { return nil }
        var anchors: [String: HomeDriverDashboardAnchor] = [:]
        var levels: Set<CGFloat> = [0]
        for card in cards {
            guard let tile = frames[card.key] else { continue }
            let y = max(0, tile.minY - grid.minY)
            let column = min(6 - card.span, max(0, Int(((tile.minX - grid.minX) / pitch).rounded())))
            anchors[card.key] = .init(column: column, y: y)
            levels.insert(y)
            levels.insert(y + tile.height + gap)
        }
        let growsLeft = resizing && widget.span < 6 && anchors[key]?.column == 6 - widget.span
        return HomeDashboardInteraction(widget: widget, frame: frame, resizing: resizing, growsLeft: growsLeft,
                                        initialDraft: cards, anchors: anchors, levels: levels.sorted(),
                                        destination: anchors[key])
    }

    static func commit(_ cards: [HomeDriverWidget], preferred key: String) -> [HomeDriverWidget] {
        guard let index = cards.firstIndex(where: { $0.key == key }) else { return cards }
        var result = cards
        let card = result.remove(at: index)
        result.insert(card, at: 0)
        return result
    }

    static func adjust(_ widget: HomeDriverWidget, by delta: Int) -> HomeDriverWidget {
        let widths = HomeDriverWidget.spans.filter { $0 >= HomeDriverWidget.minimumWidth(widget.id) }
        let current = widths.firstIndex(of: widget.span) ?? 0
        var revised = widget
        revised.width = widths[min(widths.count - 1, max(0, current + delta))]
        revised.halfRows = min(8, max(HomeDriverWidget.minimumHeight(widget.id) * 2, widget.heightUnits + delta))
        return revised
    }

    static func shift(_ cards: [HomeDriverWidget], key: String, by delta: Int) -> [HomeDriverWidget] {
        guard let index = cards.firstIndex(where: { $0.key == key }),
              cards.indices.contains(index + delta) else { return cards }
        let target = index + delta
        var result = cards
        result[index].anchor = cards[target].anchor
        result[target].anchor = cards[index].anchor
        result.swapAt(index, target)
        return result
    }
}

extension HomeDashboardInteraction {
    var resizeWidth: CGFloat { frame.width + translation.width * (growsLeft ? -1 : 1) }

    func moved(in grid: CGRect, gap: CGFloat) -> Self? {
        let pitch = (grid.width + gap) / 6
        guard pitch > 0 else { return nil }
        let x = frame.minX + translation.width - grid.minX
        let centerY = frame.midY + translation.height - grid.minY
        let column = min(6 - widget.span, max(0, Int((x / pitch).rounded())))
        guard let y = levels.min(by: {
            abs($0 + frame.height / 2 - centerY) < abs($1 + frame.height / 2 - centerY)
        }) else { return nil }
        let target = HomeDriverDashboardAnchor(column: column, y: y)
        guard target != destination else { return nil }
        var updated = self
        updated.destination = target
        return updated
    }

    func placement(for widget: HomeDriverWidget) -> [HomeDriverWidget] {
        initialDraft.map { original in
            var card = original.key == widget.key ? widget : original
            if card.key == widget.key, let destination {
                let column = growsLeft ? 6 - widget.span : min(destination.column, 6 - widget.span)
                card.anchor = .init(column: column, y: destination.y)
            } else {
                card.anchor = anchors[card.key] ?? original.anchor
            }
            return card
        }
    }

    func resized(in gridWidth: CGFloat, gap: CGFloat) -> HomeDriverWidget? {
        guard gridWidth > 0 else { return nil }
        let minimumWidth = HomeDriverWidget.minimumWidth(widget.id)
        let span = HomeDriverWidget.spans.last { span in
            let target = (gridWidth + gap) * CGFloat(span) / 6 - gap
            return span >= minimumWidth && target * (span == 6 ? 0.95 : 1) <= resizeWidth
        } ?? minimumWidth
        let measuredHeight = max(0, frame.height - HomeDashboardPlacement.height(widget.heightUnits))
        let minimumRows = HomeDriverWidget.minimumHeight(widget.id) * 2
        let rows = (minimumRows...8).last {
            HomeDashboardPlacement.height($0) + measuredHeight <= frame.height + translation.height
        } ?? minimumRows
        var revision = widget
        revision.width = span
        revision.halfRows = rows
        return revision
    }
}

enum HomeDashboardConfirmationAction: Equatable { case cancel, save }

struct HomeDashboardConfirmation: View {
    let action: HomeDashboardConfirmationAction
    let singleTitle: String
    let targetName: String
    let save: (Bool) -> Void
    let quit: () -> Void
    let resume: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presented = false
    @State private var pressed = false
    @State private var closing = false

    private var scale: CGFloat {
        if reduceMotion || closing { return 1 }
        if pressed { return 1.035 }
        return presented ? 1 : 1.055
    }

    var body: some View {
        let savesLayout = action == .save
        return ZStack {
            Color.black.opacity(presented ? 0.38 : 0).ignoresSafeArea()
                .onTapGesture { dismiss(then: resume) }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 22) {
                Text(savesLayout
                     ? "Enregistrer cette disposition pour tous ou seulement pour \(targetName) ? « Pour tous » remplace aussi les dispositions personnalisées."
                     : "Quitter la modification de la grille ? Les changements seront perdus.")
                    .font(.body)
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .accessibilityAddTraits(.isHeader)

                VStack(spacing: 8) {
                    if savesLayout {
                        Button { dismiss { save(true) } } label: {
                            confirmationLabel("Pour tous", colour: .blue)
                        }
                        Button { dismiss { save(false) } } label: {
                            confirmationLabel(singleTitle, colour: .blue)
                        }
                    } else {
                        Button { dismiss(then: quit) } label: {
                            confirmationLabel("Quitter", colour: .blue)
                        }
                    }

                    Button {
                        dismiss(then: resume)
                    } label: {
                        confirmationLabel("Continuer", colour: .white)
                    }
                    .accessibilityLabel("Continuer la modification")
                }
                .buttonStyle(HomeDashboardConfirmationPress(pressChanged: updatePress))
            }
            .padding(16)
            .frame(maxWidth: 360)
            .modifier(HomeGlass(radius: 34))
            .scaleEffect(scale)
            .opacity(presented ? 1 : 0)
            .padding(.horizontal, 20)
            .accessibilityElement(children: .contain)
        }
        .allowsHitTesting(presented && !closing)
        .task {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
            guard !Task.isCancelled, !closing else { return }
            withAnimation(.easeOut(duration: reduceMotion ? 0.14 : 0.24)) { presented = true }
        }
    }

    private func updatePress(_ pressing: Bool) {
        guard !closing, pressed != pressing else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: pressing ? 0.10 : 0.16)) {
            pressed = pressing
        }
    }

    private func dismiss(then complete: @escaping () -> Void) {
        guard !closing else { return }
        withAnimation(.easeOut(duration: reduceMotion ? 0.14 : 0.21), completionCriteria: .logicallyComplete) {
            closing = true
            pressed = false
            presented = false
        } completion: {
            complete()
        }
    }

    private func confirmationLabel(_ title: String, colour: Color) -> some View {
        Text(title)
            .font(.body.weight(.semibold))
            .foregroundStyle(colour)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(.white.opacity(0.12), in: Capsule())
            .contentShape(Capsule())
    }
}

struct HomeDashboardConfirmationPress: ButtonStyle {
    let pressChanged: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.88 : 1)
            .onChange(of: configuration.isPressed) { _, pressed in pressChanged(pressed) }
    }
}

struct HomeDashboardEditHandle: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .modifier(HomeGlass(radius: 12, clear: true))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

struct HomeDashboardDragPreview<Content: View>: View {
    let active: HomeDashboardInteraction
    let frame: CGRect?
    let origin: CGPoint
    @ViewBuilder let content: () -> Content

    var body: some View {
        Group {
            if active.resizing {
                let tile = frame ?? active.frame
                let width = max(tile.width, active.resizeWidth)
                let x = active.growsLeft ? tile.maxX - width : tile.minX
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .frame(width: width + 5, height: max(tile.height, active.frame.height + active.translation.height) + 5)
                    .offset(x: x - origin.x - (active.growsLeft ? 5 : 0), y: tile.minY - origin.y)
            } else {
                content()
                    .frame(width: active.frame.width, height: active.frame.height, alignment: .topLeading)
                    .shadow(color: .black.opacity(0.5), radius: 12, y: 5)
                    .offset(x: active.frame.minX - origin.x + active.translation.width,
                            y: active.frame.minY - origin.y + active.translation.height)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct HomeDashboardTouchBridge: UIViewRepresentable {
    let holdDuration: Double
    let classify: (CGPoint) -> Bool?
    let begin: (CGPoint, Bool) -> Void
    let move: (CGPoint, CGSize) -> Void
    let end: (CGPoint, Bool) -> Void

    func makeUIView(context: Context) -> Host { Host() }

    func updateUIView(_ uiView: Host, context: Context) {
        uiView.recognizer.holdDuration = holdDuration
        uiView.recognizer.classify = classify
        uiView.recognizer.begin = begin
        uiView.recognizer.move = move
        uiView.recognizer.end = end
        uiView.attach()
    }

    static func dismantleUIView(_ uiView: Host, coordinator: ()) {
        uiView.detach()
    }

    final class Host: UIView {
        let recognizer = HomeDashboardTouchGesture(target: nil, action: nil)

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attach()
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            attach()
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        func attach() {
            guard window != nil else { detach(); return }
            var parent = superview
            while let view = parent {
                if let scrollView = view as? UIScrollView {
                    guard recognizer.view !== scrollView else { return }
                    detach()
                    scrollView.addGestureRecognizer(recognizer)
                    scrollView.panGestureRecognizer.require(toFail: recognizer)
                    return
                }
                parent = view.superview
            }
        }

        func detach() { recognizer.view?.removeGestureRecognizer(recognizer) }
    }
}

final class HomeDashboardTouchGesture: UIGestureRecognizer {
    var holdDuration = 0.5
    var classify: ((CGPoint) -> Bool?)?
    var begin: ((CGPoint, Bool) -> Void)?
    var move: ((CGPoint, CGSize) -> Void)?
    var end: ((CGPoint, Bool) -> Void)?
    private var primary: UITouch?
    private var secondary: UITouch?
    private var origin = CGPoint.zero
    private var lastSecondaryY: CGFloat = 0
    private var resizing = false
    private var hold: Task<Void, Never>?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if primary != nil {
            if isEditing, secondary == nil, let touch = touches.first {
                secondary = touch
                lastSecondaryY = location(touch).y
            } else if !isEditing {
                state = .failed
            }
            return
        }
        guard touches.count == 1, let touch = touches.first else { state = .failed; return }
        origin = location(touch)
        guard let resizing = classify?(origin) else { state = .failed; return }
        primary = touch
        self.resizing = resizing
        if !resizing {
            let duration = holdDuration
            hold = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(duration)) } catch { return }
                guard let self, primary != nil, state == .possible else { return }
                start()
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let primary, touches.contains(primary) {
            let point = location(primary)
            let translation = CGSize(width: point.x - origin.x, height: point.y - origin.y)
            let tolerance: CGFloat = resizing ? 8 : 16
            if state == .possible, hypot(translation.width, translation.height) > tolerance {
                if resizing { start() } else { state = .failed }
            }
            if isEditing {
                state = .changed
                move?(point, translation)
            }
        }
        if isEditing, let secondary, touches.contains(secondary), let scroll = view as? UIScrollView {
            let y = location(secondary).y
            let inset = scroll.adjustedContentInset
            let minY = -inset.top
            let maxY = max(minY, scroll.contentSize.height - scroll.bounds.height + inset.bottom)
            let offset = min(maxY, max(minY, scroll.contentOffset.y + lastSecondaryY - y))
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: offset), animated: false)
            lastSecondaryY = y
            if let primary {
                let point = location(primary)
                move?(point, CGSize(width: point.x - origin.x, height: point.y - origin.y))
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches, cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches, cancelled: true)
    }

    override func reset() {
        hold?.cancel()
        hold = nil
        primary = nil
        secondary = nil
    }

    private var isEditing: Bool { state == .began || state == .changed }

    private func start() {
        state = .began
        begin?(origin, resizing)
    }

    private func finish(_ touches: Set<UITouch>, cancelled: Bool) {
        if let secondary, touches.contains(secondary) { self.secondary = nil }
        guard let primary, touches.contains(primary) else { return }
        if isEditing {
            end?(location(primary), cancelled)
            state = cancelled ? .cancelled : .ended
        } else {
            state = .failed
        }
    }

    private func location(_ touch: UITouch) -> CGPoint {
        touch.location(in: view?.window)
    }
}
