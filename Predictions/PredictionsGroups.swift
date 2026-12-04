//
//  PredictionsGroups.swift
//  Formulive
//
//  Groupes privés : liste, création, entrée par code, classement, administration du propriétaire,
//  réponses propres au groupe (liées aux réponses globales par défaut).
//

import SwiftUI

struct PixelShareIcon: View {
    private static let rows = [".......##", ".......##", "....###..", "..##.....", "##.......", "##.......", "..##.....", "....###..", ".......##", ".......##"]
    var body: some View {
        Canvas { ctx, size in
            let px = floor(min(size.width / 9, size.height / 10))
            let ox = (size.width - px * 9) / 2, oy = (size.height - px * 10) / 2
            for (y, row) in Self.rows.enumerated() {
                for (x, ch) in row.enumerated() where ch == "#" {
                    ctx.fill(Path(CGRect(x: ox + CGFloat(x) * px, y: oy + CGFloat(y) * px, width: px, height: px)), with: .foreground)
                }
            }
        }.accessibilityHidden(true)
    }
}

struct PRankLine: View {
    @Environment(PredictionsStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let index: Int
    let row: PRankRow
    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: row.rank.map { "#\($0)" } ?? "—").font(.px(13)).foregroundStyle((row.rank ?? 99) <= 3 ? PPalette.warn : PPalette.dim).frame(width: 36, alignment: .leading)
            PHelmetAvatar(helmet: row.helmet, size: 26)
            Text(verbatim: row.name).font(.px(13)).foregroundStyle(row.isMe ? PPalette.good : PPalette.ink).lineLimit(1)
            if row.events.contains(.perfect) { Image(systemName: "sparkles").font(.system(size: 10)).foregroundStyle(PPalette.warn) }
            if row.events.contains(.streak) { Image(systemName: "flame.fill").font(.system(size: 10)).foregroundStyle(.orange) }
            if store.isFavorite(row.id) { Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(PPalette.warn) }
            if store.isFriend(row.id) { Image(systemName: "person.2.fill").font(.system(size: 10)).foregroundStyle(PPalette.good) }
            Spacer()
            VStack(alignment: .trailing, spacing: 0) {
                Text(verbatim: String(format: "%.1f", row.score)).font(.px(14))
                Text(verbatim: String(format: "GP %.0f%% · S %.0f%%", row.gp * 100, row.season * 100)).font(.px(9, .regular)).foregroundStyle(PPalette.dim)
            }
        }
        .padding(.vertical, 4).padding(.horizontal, 6)
        .background(row.isMe ? PPalette.good.opacity(0.12) : .clear)
        .overlay { if !row.events.isEmpty { PEventEdge(events: row.events, animated: !reduceMotion) } }
        .padding(.vertical, 1)
    }
}

/// Cadre animé autour d'une ligne du classement : doré qui tourne (Grand Prix parfait), sinon braise qui pulse (série).
struct PEventEdge: View {
    let events: Set<PRowEvent>
    var animated = true

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animated)) { ctx in
            let t = animated ? ctx.date.timeIntervalSinceReferenceDate : 0
            if events.contains(.perfect) {
                PixelShape(notch: 3)
                    .stroke(AngularGradient(colors: [PPalette.warn, .white, PPalette.warn, .orange, PPalette.warn],
                                            center: .center, angle: .degrees((t * 90).truncatingRemainder(dividingBy: 360))), lineWidth: 2)
                    .shadow(color: PPalette.warn.opacity(0.7), radius: 4)
            } else {
                let pulse = 0.5 + 0.5 * sin(t * 2.5)
                PixelShape(notch: 3)
                    .stroke(Color.orange.mix(with: .red, by: pulse).opacity(0.6 + 0.4 * pulse), lineWidth: 2)
                    .shadow(color: .orange.opacity(0.3 + 0.4 * pulse), radius: 3 + 3 * pulse)
            }
        }
        .allowsHitTesting(false)
    }
}
