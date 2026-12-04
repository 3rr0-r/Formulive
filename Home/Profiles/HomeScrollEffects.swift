import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeListTopFade: ViewModifier {
    static let space = "home-list-scroll"
    let overlap: CGFloat
    private let fadeLength: CGFloat
    private let fullBlurY: CGFloat

    init(displayScale: CGFloat, available: CGFloat) {
        let blurLength: CGFloat = 150
        let fadeOffset: CGFloat = 100
        let totalHeight = fadeOffset + blurLength
        let pointsPerPixel = min(1 / max(displayScale, 1), max(0, available) / totalHeight)
        overlap = totalHeight * pointsPerPixel
        fadeLength = blurLength * pointsPerPixel
        fullBlurY = overlap - blurLength * pointsPerPixel
    }

    var visibilityMask: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
                .frame(height: fadeLength)
            Rectangle().fill(.white)
        }
    }

    func body(content: Content) -> some View {
        content.modifier(HomeDriverProfileScrollBlur(height: overlap - fullBlurY, space: Self.space,
                                                      bandTop: fullBlurY))
    }
}

struct HomeDashboardCatalogueFade: ViewModifier {
    static let space = "home-dashboard-catalogue"
    let height: CGFloat

    func body(content: Content) -> some View {
        content.modifier(HomeDriverProfileScrollBlur(height: height, space: Self.space))
    }
}

struct HomeDashboardCatalogueScroll<Header: View, Content: View>: View {
    let scroll: HomePanelDrag
    @Binding var atTop: Bool
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: (CGFloat) -> Content

    @State private var headerHeight: CGFloat = 44

    var body: some View {
        let fadeHeight = headerHeight + 12
        ScrollView {
            content(fadeHeight)
                .padding(.bottom, 8)
        }
        .contentMargins(.top, headerHeight + 8, for: .scrollContent)
        .coordinateSpace(name: HomeDashboardCatalogueFade.space)
        .mask(alignment: .top) {
            VStack(spacing: 0) {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .white.opacity(0.12), location: 0.56),
                    .init(color: .white, location: 1)
                ], startPoint: .top, endPoint: .bottom)
                .frame(height: fadeHeight)
                Rectangle().fill(.white)
            }
        }
        .overlay(alignment: .top) {
            header()
                .padding(.top, 6)
                .padding(.bottom, 6)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
        }
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y <= -geometry.contentInsets.top + 1
        } action: { _, top in
            atTop = top
        }
        .simultaneousGesture(scroll)
    }
}

struct HomeDriverProfileScrollFade: View {
    static let space = "home-driver-profile-results"
    let displayScale: CGFloat

    var height: CGFloat { 150 / max(1, displayScale) }

    /// Aucun voile noir : le fond coloré reste intact, seules les tuiles s'estompent (HomeDriverProfileScrollBlur).
    var body: some View { Color.clear.frame(height: height).allowsHitTesting(false).accessibilityHidden(true) }
}

struct HomeDriverProfileScrollBlur: ViewModifier {
    let height: CGFloat
    var space = HomeDriverProfileScrollFade.space
    var bandTop: CGFloat = 0
    @State private var visibleBand: CGRect?

    private static let levels: [CGFloat] = [20, 13, 7, 3, 0]

    func body(content: Content) -> some View {
        let height = self.height
        let space = self.space
        let bandTop = self.bandTop
        return content
            .mask {
                if let visibleBand {
                    stripMask(in: visibleBand, level: Self.levels.count - 1)
                } else {
                    Rectangle().fill(.white)
                }
            }
            .overlay {
                if let visibleBand {
                    let step = height / CGFloat(Self.levels.count - 1)
                    ForEach(Self.levels.indices.dropLast(), id: \.self) { level in
                        let start = step * CGFloat(level - 1)
                        let end = step * CGFloat(level + 1)
                        if visibleBand.maxY > start, visibleBand.minY < end {
                            content.blur(radius: Self.levels[level])
                                .mask { stripMask(in: visibleBand, level: level) }
                                .blendMode(.plusLighter)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .compositingGroup()
            .onGeometryChange(for: CGRect?.self) { geometry in
                let frame = geometry.frame(in: .named(space))
                guard height > 0, frame.height > 0, frame.minY < bandTop + height,
                      frame.maxY > 0 else { return nil }
                return CGRect(x: 0, y: frame.minY - bandTop, width: 0, height: frame.height)
            } action: { visibleBand = $0 }
    }

    // Adjacent masks add up to one, so each horizontal pixel row blends two blur radii.
    private func stripMask(in frame: CGRect, level: Int) -> LinearGradient {
        let last = Self.levels.count - 1
        let step = height / CGFloat(last)
        let boundaries = (0...last).map { CGFloat($0) * step }
        let positions = [frame.minY] + boundaries.filter { frame.minY < $0 && $0 < frame.maxY } + [frame.maxY]
        let stops = positions.map { y in
            let index = min(CGFloat(last), max(0, y / step))
            let weight = max(0, 1 - abs(index - CGFloat(level)))
            return Gradient.Stop(color: .white.opacity(Double(weight)), location: (y - frame.minY) / frame.height)
        }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }
}
