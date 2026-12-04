import SwiftUI

/// Écurie et pilote favoris : leurs couleurs habillent la monoplace et le casque de l'accueil.
enum HomeFavorites {
    static let teamNameKey = "favoriteTeamName"
    static let teamColourKey = "favoriteTeamColour"
    static let driverIDKey = "favoriteDriverID"
    static let driverNameKey = "favoriteDriverName"
    static let driverColourKey = "favoriteDriverColour"

    /// Les archives et le direct nomment parfois une écurie différemment (« Red Bull » / « Red Bull Racing ») : même écurie si l'un contient l'autre.
    static func sameTeam(_ a: String, _ b: String) -> Bool {
        let x = a.lowercased(), y = b.lowercased()
        return !x.isEmpty && !y.isEmpty && (x == y || x.contains(y) || y.contains(x))
    }

    static func hex(_ colour: Color) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(colour).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    static func colour(hex: String) -> Color? {
        guard hex.count == 6, let v = UInt32(hex, radix: 16) else { return nil }
        return Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}

/// Étoile des fiches pilote et écurie : ajoute ou retire le favori. Si un autre favori existe, demande confirmation en le nommant.
struct HomeFavoriteStar: View {
    let isOn: Bool
    /// Nom du favori actuel quand c'est quelqu'un d'autre (vide sinon).
    let otherName: String
    let set: () -> Void
    let clear: () -> Void
    @State private var confirming = false

    var body: some View {
        Button {
            HomeHaptics.selection()
            if isOn { clear() } else if otherName.isEmpty { set() } else { confirming = true }
        } label: {
            Image(systemName: isOn ? "star.fill" : "star")
                .foregroundStyle(isOn ? Color.yellow : Color.primary)
                .frame(width: 44, height: 44)
                .modifier(HomeGlass(radius: 22))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(isOn ? "Retirer des favoris" : "Ajouter aux favoris"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .alert("Remplacer votre favori ?", isPresented: $confirming) {
            Button("Remplacer", role: .destructive) { set() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(otherName) est votre favori actuel. Le remplacer ?")
        }
    }
}
