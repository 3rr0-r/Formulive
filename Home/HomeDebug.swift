import SwiftUI

/// Réglages locaux de debug (visibles seulement si APP_DEBUG) : modifient l'accueil sur cet appareil, rien n'est envoyé.
enum HomeDebug {
    static let cycleKey = "debugHeroCycle"
    static let liveKey = "debugHeroLive"
}

struct HomeDebugSettings: View {
    @AppStorage(HomeDebug.cycleKey) private var cycle = false
    @AppStorage(HomeDebug.liveKey) private var live = false

    var body: some View {
        if APP_DEBUG {
            Group {
                Toggle(isOn: $cycle) {
                    Label { Text("Parcourir la saison (10 s)") } icon: { Image(systemName: "arrow.triangle.2.circlepath") }
                }
                Toggle(isOn: $live) {
                    Label { Text("Forcer l'état « en direct »") } icon: { Image(systemName: "dot.radiowaves.left.and.right") }
                }
                NavigationLink {
                    HomeTopoDebug()
                } label: {
                    Label { Text("Fond topographique") } icon: { Image(systemName: "map") }
                }
                NavigationLink {
                    HomeLandscapeGallery()
                } label: {
                    Label { Text("Galerie des paysages") } icon: { Image(systemName: "mountain.2") }
                }
            }
        }
    }
}

/// Tous les paysages du calendrier d'un coup, pour les relire.
struct HomeLandscapeGallery: View {
    private let items: [(String, String, String)] = [
        ("Melbourne", "AUS", "Melbourne"), ("Shanghai", "CHN", "Shanghai"), ("Suzuka", "JPN", "Suzuka"), ("Sakhir", "BRN", "Sakhir"),
        ("Jeddah", "KSA", "Jeddah"), ("Miami", "USA", "Miami"), ("Montréal", "CAN", "Montréal"), ("Monaco", "MON", "Monaco"),
        ("Barcelone", "ESP", "Barcelona"), ("Spielberg", "AUT", "Spielberg"), ("Silverstone", "GBR", "Silverstone"),
        ("Spa", "BEL", "Spa-Francorchamps"), ("Budapest", "HUN", "Budapest"), ("Zandvoort", "NED", "Zandvoort"),
        ("Monza", "ITA", "Monza"), ("Madrid", "ESP", "Madrid"), ("Bakou", "AZE", "Baku"), ("Singapour", "SGP", "Singapore"),
        ("Austin", "USA", "Austin"), ("Mexico", "MEX", "Mexico City"), ("São Paulo", "BRA", "São Paulo"),
        ("Las Vegas", "USA", "Las Vegas"), ("Lusail", "QAT", "Lusail"), ("Abu Dhabi", "UAE", "Yas Island"),
    ]
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(items, id: \.0) { item in
                    ZStack(alignment: .topLeading) {
                        LinearGradient(colors: [Color(red: 0.35, green: 0.12, blue: 0.16), Color(red: 0.1, green: 0.14, blue: 0.3)],
                                       startPoint: .topTrailing, endPoint: .bottomLeading)
                        HomeLandscape(code: item.1, location: item.2, tint: Color(red: 0.85, green: 0.3, blue: 0.35))
                        Text(verbatim: item.0).font(.headline).foregroundStyle(.white).padding(12)
                    }
                    .frame(height: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                }
            }
            .padding(16)
        }
        .background(Color.black)
        .navigationTitle(Text("Paysages"))
    }
}

/// Fenêtre vide pour régler le fond topographique : touchez / glissez pour le faire réagir.
struct HomeTopoDebug: View {
    @State private var speed = 1.0
    @State private var levels = 20.0
    private let theme = HomeCountryTheme.resolve("USA")

    var body: some View {
        ZStack(alignment: .bottom) {
            HomeTopoBackground(theme: theme, speed: speed, levels: levels)
            VStack(spacing: 6) {
                HStack { Text("Vitesse"); Slider(value: $speed, in: 0.2...6) }
                HStack { Text("Courbes"); Slider(value: $levels, in: 6...30) }
            }
            .font(.footnote).foregroundStyle(.white).padding(14)
            .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(16).padding(.bottom, 40)
        }
        .background(Color.black)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { HomeTouchField.shared.touch($0.location) }
            .onEnded { _ in HomeTouchField.shared.end() })
        .navigationTitle(Text("Fond topographique"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
