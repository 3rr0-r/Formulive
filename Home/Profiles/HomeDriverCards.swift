import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

nonisolated struct HomeDriverListSnap: ScrollTargetBehavior {
    static let cardSpacing: CGFloat = 6
    let count: Int
    var gap: CGFloat = 0

    static func cardHeight(emphasis: CGFloat) -> CGFloat {
        HomeCircuitListSnap.pitch - cardSpacing + 60 * emphasis
    }

    static func emphasis(for index: Int, at position: CGFloat) -> CGFloat {
        max(0, 1 - abs(CGFloat(index) - position))
    }

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard count > 0 else { return }
        HomeCircuitListSnap(count: count, gap: gap).updateTarget(&target, context: context)
    }
}

struct HomeDriverCard: View {
    let driver: HomeDriverArchive.Driver
    let archive: HomeDriverArchive
    let media: HomeDriverMedia
    let subtitle: String
    let teams: [String]
    let badge: String?
    let emphasis: CGFloat

    var body: some View {
        let country = driver.countryCode.lowercased()
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                if let badge {
                    Text(badge).font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: driver.name)
                    .font(.system(size: 17 + 4 * emphasis, weight: .medium))
                    .lineLimit(2)
                if teams.isEmpty {
                    Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if !teams.isEmpty {
                    HomeDriverTeamLine(teams: teams, archive: archive, media: media)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HomeDriverArtwork(driver: driver, portrait: media.portraits[driver.id], flag: media.flags[country])
                .frame(width: 92 + 25 * emphasis)
                .accessibilityHidden(true)
        }
        .padding(.leading, 12)
        .foregroundStyle(.primary)
        .frame(height: HomeDriverListSnap.cardHeight(emphasis: emphasis))
        .clipShape(RoundedRectangle(cornerRadius: 16 + 10 * emphasis))
        .modifier(HomeGlass(radius: 16 + 10 * emphasis))
        .contentShape(Rectangle())
    }
}

struct HomeDriverTeamLine: View {
    let teams: [String]
    let archive: HomeDriverArchive
    let media: HomeDriverMedia

    var body: some View {
        let ordered = teams.sorted { left, right in
            return (archive.constructors[left] ?? left) < (archive.constructors[right] ?? right)
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ForEach(ordered, id: \.self) { team in teamLabel(team) }
            }
            .fixedSize(horizontal: true, vertical: false)
            if let team = ordered.first {
                HStack(spacing: 4) {
                    teamLabel(team)
                    if ordered.count > 1 {
                        Text("+\(ordered.count - 1)")
                            .fixedSize()
                    }
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ordered.compactMap { archive.constructors[$0] }.joined(separator: ", "))
    }

    private func teamLabel(_ team: String) -> some View {
        HStack(spacing: 4) {
            if let asset = media.teamLogos?[team], let logo = asset.image {
                Image(uiImage: logo).resizable().scaledToFit()
                    .frame(width: 20, height: 13)
                    .shadow(color: asset.glow?.opacity(0.82) ?? .clear, radius: 1.4, x: 0, y: 0)
                    .shadow(color: asset.glow?.opacity(0.36) ?? .clear, radius: 2.7, x: 0, y: 0)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "flag.checkered")
                    .font(.system(size: 9, weight: .medium))
                    .frame(width: 16, height: 13)
                    .accessibilityHidden(true)
            }
            Text(verbatim: archive.constructors[team] ?? team).lineLimit(1)
        }
    }
}
