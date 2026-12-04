import SwiftUI

/// Brique commune des vues « voitures pixel-art » (résultats, grille) : la voiture animée, son étiquette
/// et la bulle d'informations qui s'ouvre à côté de la voiture touchée.
struct HomeRaceCar: View {
    let colour: Color
    let number: Int
    let compound: String?
    let title: String
    let subtitle: String
    let width: CGFloat
    let selected: Bool
    /// Nom et temps : apparaissent quand la voiture s'est arrêtée.
    var labelVisible = true
    var labelDelay: Double = 0
    let action: () -> Void

    var body: some View {
        Button {
            HomeHaptics.selection()
            action()
        } label: {
            VStack(spacing: 2) {
                HomePixelSprite(frames: HomeSprites.car, tint: colour, fps: 25.0 / 3, number: number,
                                rim: HomeRaceTyre.colour(compound), mirrored: true)
                    .frame(width: width, height: width * 50 / 162)
                    .shadow(color: selected ? colour.opacity(0.8) : .clear, radius: 8)
                (Text(title).font(.system(size: 10, weight: .bold))
                    + Text(subtitle.isEmpty ? "" : " " + subtitle).font(.system(size: 9).monospacedDigit())
                        .foregroundStyle(.secondary))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .opacity(labelVisible ? 1 : 0)
                    .animation(.easeIn(duration: 0.3).delay(labelVisible ? labelDelay : 0), value: labelVisible)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(subtitle)")
    }
}

enum HomeRaceTyre {
    /// Bande de couleur du flanc, comme sur les pneus Pirelli : rouge tendre, jaune medium, blanc dur,
    /// vert intermédiaire, bleu pluie.
    static func colour(_ compound: String?) -> Color? {
        switch compound?.uppercased() {
        case "SOFT": Color(red: 0.93, green: 0.13, blue: 0.16)
        case "MEDIUM": Color(red: 1, green: 0.84, blue: 0.1)
        case "HARD": .white
        case "INTERMEDIATE": Color(red: 0.2, green: 0.8, blue: 0.3)
        case "WET": Color(red: 0.15, green: 0.4, blue: 1)
        default: nil
        }
    }
}

struct HomeDriverBubble: View {
    static let size = CGSize(width: 270, height: 132)

    let title: String
    let subtitle: String
    let stats: [(title: LocalizedStringKey, value: String)]
    let tyre: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline.bold()).lineLimit(1)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                if let colour = HomeRaceTyre.colour(tyre) {
                    HStack(spacing: 4) {
                        Capsule().fill(colour).frame(width: 12, height: 5)
                        Text((tyre ?? "").capitalized).font(.caption2)
                    }
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), spacing: 5) {
                ForEach(Array(stats.enumerated()), id: \.offset) { _, stat in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(stat.title).font(.system(size: 10)).foregroundStyle(.secondary)
                        Text(stat.value).font(.caption.monospacedDigit())
                    }
                }
            }
        }
        .padding(10)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .modifier(HomeGlass(radius: 14))
    }

    /// Centre de la bulle : sous la voiture, au-dessus si elle sortirait du cadre, et jamais hors des bords.
    static func centre(car: CGPoint, laneHeight: CGFloat, in content: CGSize) -> CGPoint {
        let x = min(max(car.x, size.width / 2), max(size.width / 2, content.width - size.width / 2))
        var y = car.y + laneHeight / 2 + 4 + size.height / 2
        if y + size.height / 2 > content.height { y = car.y - laneHeight / 2 - 4 - size.height / 2 }
        return CGPoint(x: x, y: max(size.height / 2, y))
    }
}

private struct OpenGrid3DKey: EnvironmentKey {
    static let defaultValue: (_ year: Int, _ sessionKey: Int) -> Void = { _, _ in }
}

extension EnvironmentValues {
    /// Ouvre l'onglet Grille 3D sur la grille de départ d'une session.
    var openGrid3D: (_ year: Int, _ sessionKey: Int) -> Void {
        get { self[OpenGrid3DKey.self] }
        set { self[OpenGrid3DKey.self] = newValue }
    }
}

private struct ChartDismissKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    /// Incrémenté à chaque toucher dans la page d'analyse : les graphiques ferment leur bulle.
    var chartDismissTick: Int {
        get { self[ChartDismissKey.self] }
        set { self[ChartDismissKey.self] = newValue }
    }
}

/// Position d'un groupe de voitures : parti à droite, garé à son temps, ou parti vers la gauche.
enum HomeCarPose { case right, parked, left }
