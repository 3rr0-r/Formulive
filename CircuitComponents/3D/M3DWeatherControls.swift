import SwiftUI

struct M3DWeatherControls: View {
    @Bindable var state: M3DWeatherState
    var body: some View {
        VStack(alignment: .leading,spacing: 10) {
            HStack(spacing: 8) {
                ForEach(M3DWeatherLayer.allCases) { layer in
                    let selected = state.layer == layer
                    Button { state.layer = layer } label: {
                        VStack(spacing: 4) {
                            Image(systemName: layer.symbol).font(.system(size: 18, weight: .semibold))
                            Text(layer.title).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                        .foregroundStyle(selected ? Color.accentColor : Color.primary)
                        .background(selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(M3DWeatherText.text("Weather layer") + ": " + layer.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            if M3DWeatherDebugOptions.enabled && state.layer == .wind {
                M3DWindDebugControls()
            }
            if M3DWeatherDebugOptions.enabled && state.layer == .precipitation {
                M3DRainDebugControls()
            }
            if state.layer != .none {
                HStack {
                    Text(M3DWeatherText.text("Opacity"))
                    Slider(value: $state.opacity,in: 0.1...0.8)
                        .accessibilityLabel(M3DWeatherText.text("Opacity"))
                }
                Text(M3DWeatherText.text("Model data, not radar. Detail depends on the source resolution."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false,vertical: true)
                if state.loading && !((state.layer == .wind && M3DWindDebug.shared.useSimulation)
                    || (state.layer == .precipitation && M3DRainDebug.shared.useSimulation)) {
                    HStack(spacing: 8) {
                        CircuitLoadingIndicator(diameter: 18)
                        Text(M3DWeatherText.text("Downloading weather…"))
                    }.font(.caption)
                }
                if let error = state.error, !((state.layer == .wind && M3DWindDebug.shared.useSimulation)
                    || (state.layer == .precipitation && M3DRainDebug.shared.useSimulation)) {
                    Text(verbatim: error).font(.caption).foregroundStyle(.orange)
                    Button(M3DWeatherText.text("Retry")) { state.requestRetry() }
                }
                Link("Open-Meteo · CC BY 4.0",destination: URL(string: "https://open-meteo.com/")!)
                    .font(.caption)
            }
        }
    }
}

struct M3DWeatherLegend: View {
    let state: M3DWeatherState
    let clock: M3DSolarClock
    let date: () -> Date
    let center: SIMD2<Float>
    @AppStorage(AppPreferenceKey.temperature) private var temperatureUnit = AppTemperatureUnit.celsius
    @AppStorage(AppPreferenceKey.distance) private var distanceUnit = AppDistanceUnit.kilometres

    private func range(_ layer: M3DWeatherLayer) -> (Float,Float) {
        switch layer {
        case .temperature: return (-20,50)
        case .wind: return (0,120)
        case .precipitation: return (0,60)
        case .none: return (0,1)
        }
    }
    private func label(_ value: Float,layer: M3DWeatherLayer) -> String {
        switch layer {
        case .temperature: return String(format: "%.0f %@",temperatureUnit.converted(Double(value)),temperatureUnit.symbol)
        case .wind: return String(format: "%.0f %@",distanceUnit.converted(Double(value)),distanceUnit.speedSymbol)
        case .precipitation: return String(format: "%.1f mm / 1 h",value)
        case .none: return "—"
        }
    }
    private func time(_ date: Date) -> String {
        let formatter = DateFormatter(); formatter.locale = CircuitL10n.currentLocale
        formatter.timeZone = clock.timeZone; formatter.dateStyle = .short; formatter.timeStyle = .short
        return formatter.string(from: date)
    }
    var body: some View {
        TimelineView(.periodic(from: .now,by: 30)) { _ in
            let instant = date(), layer = state.layer
            let field = state.field, frame = field?.frame(at: instant)
            let value = frame?.sample(east: center.x,north: center.y)
            let limits = range(layer)
            let simulatedWind = layer == .wind && M3DWindDebug.shared.useSimulation
            let simulatedRain = layer == .precipitation && M3DRainDebug.shared.useSimulation
            let adjustedRain = layer == .precipitation && M3DWeatherDebugOptions.enabled
                && M3DRainDebug.shared.intensityMultiplier != 1
            let rawScalar = value?.scalar(layer)
            let displayedScalar: Float? = simulatedWind ? Float(M3DWindDebug.shared.speedKmh)
                : simulatedRain ? Float(M3DRainDebug.shared.millimetresPerHour)
                : adjustedRain ? rawScalar.map { $0*Float(M3DRainDebug.shared.intensityMultiplier) } : rawScalar
            VStack(alignment: .leading,spacing: 6) {
                HStack {
                    Label(layer.title,systemImage: layer.symbol).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    if let scalar = displayedScalar {
                        Text(verbatim: label(scalar,layer: layer)).font(.subheadline.monospacedDigit())
                    }
                }
                Text(verbatim: time(instant)).font(.caption.monospacedDigit())
                if displayedScalar != nil {
                    let colors = (0...10).map { i -> Color in
                        let rgba = M3DWeatherPalette.color(limits.0+(limits.1-limits.0)*Float(i)/10,layer: layer)
                        return Color(red: Double(rgba.x),green: Double(rgba.y),blue: Double(rgba.z),opacity: 1)
                    }
                    LinearGradient(colors: colors,startPoint: .leading,endPoint: .trailing)
                        .frame(height: 5).clipShape(Capsule())
                    HStack {
                        Text(verbatim: label(limits.0,layer: layer)); Spacer()
                        Text(verbatim: label(limits.1,layer: layer))
                    }.font(.caption2)
                    if simulatedWind {
                        Text(verbatim: "VENT SIMULÉ · vitesse de base")
                            .font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                        Text(verbatim: "Direction vers \(Int(M3DWindDebug.shared.directionDegrees))° · variation ±\(Int(M3DWindDebug.shared.variationDegrees))°")
                            .font(.caption2)
                    } else if simulatedRain {
                        Text(verbatim: "PLUIE SIMULÉE · quantité de test")
                            .font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                    } else {
                        if adjustedRain {
                            Text(verbatim: "DEBUG · intensité réelle multipliée")
                                .font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                        }
                        Text(M3DWeatherText.text(field?.product == "archived_forecast" ? "Archived forecast · hourly" : "Forecast · hourly"))
                            .font(.caption2).foregroundStyle(.secondary)
                        if field?.stale == true || state.error != nil {
                            Text(M3DWeatherText.text("Cached data · update unavailable")).font(.caption2).foregroundStyle(.orange)
                        }
                    }
                } else if state.loading {
                    Text(M3DWeatherText.text("Downloading weather…")).font(.caption)
                } else {
                    Text(verbatim: state.error ?? M3DWeatherText.text("No weather data at this time."))
                        .font(.caption).foregroundStyle(.orange)
                }
                Link("Open-Meteo · CC BY 4.0",destination: URL(string: "https://open-meteo.com/")!)
                    .font(.system(size: 9)).foregroundStyle(.secondary)
            }
            .padding(12).frame(width: 230)
            .modifier(CircuitControlGlass(shape: RoundedRectangle(cornerRadius: 16)))
        }
    }
}

// Developer-only labels intentionally stay outside the production string catalog.
@MainActor
private struct M3DWindDebugControls: View {
    @Bindable private var debug = M3DWindDebug.shared
    @State private var expanded = false
    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            ScrollView {
                VStack(alignment: .leading,spacing: 12) {
                    Toggle("Générer un vent de test",isOn: $debug.simulated)
                    Text(verbatim: debug.simulated ? "VENT SIMULÉ · aucune donnée serveur nécessaire" : "Vent réel · réglages visuels uniquement")
                        .font(.caption).foregroundStyle(.orange)
                    if debug.simulated {
                        slider("Vitesse de base",value: $debug.speedKmh,range: 0...200,unit: "km/h")
                        slider("Direction vers",value: $debug.directionDegrees,range: 0...360,unit: "°")
                        slider("Variation de direction ±",value: $debug.variationDegrees,range: 0...180,unit: "°")
                        slider("Rafales",value: $debug.gusts,range: 0...1,unit: "×",digits: 2)
                        slider("Période des variations",value: $debug.evolutionSeconds,range: 1...30,unit: "s")
                        Text(verbatim: "0° = nord · 90° = est. Variation 0° : direction constante. Rafales 0 : vitesse constante.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Nouvelle variation") { debug.seed += 1 }
                    }
                    Divider()
                    slider("Épaisseur",value: $debug.width,range: 0.5...8,unit: "×",digits: 1)
                    slider("Longueur",value: $debug.length,range: 0.25...5,unit: "×",digits: 1)
                    slider("Opacité",value: $debug.opacityMultiplier,range: 0.25...3,unit: "×",digits: 1)
                    slider("Déplacement visuel",value: $debug.advection,range: 1...80,unit: "×")
                    slider("Densité",value: $debug.density,range: 0.1...1,unit: "×",digits: 1)
                    slider("Surélévation",value: $debug.altitude,range: 0...100,unit: "m")
                    slider("Épaisseur du volume d’air",value: $debug.depth,range: 0.25...3,unit: "×",digits: 1)
                    Text(verbatim: "Le déplacement visuel accélère les particules, sans modifier la vitesse météo ni sa couleur. Densité limitée à 1 536 traits, croissante avec le vent, avec adaptation aux performances.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Préréglage bien visible") { debug.visiblePreset() }
                    Button("Réinitialiser les curseurs") { debug.reset() }
                }.padding(.vertical,8)
            }.frame(maxHeight: 340)
        } label: {
            Label("Debug du vent",systemImage: "ladybug")
        }
    }
    private func slider(_ title: String,value: Binding<Double>,range: ClosedRange<Double>,unit: String,digits: Int = 0) -> some View {
        VStack(alignment: .leading,spacing: 3) {
            HStack {
                Text(verbatim: title); Spacer(minLength: 4)
                Text(verbatim: String(format: "%.*f %@",digits,value.wrappedValue,unit))
                    .monospacedDigit()
            }.font(.caption)
            Slider(value: value,in: range).accessibilityLabel(Text(verbatim: title))
        }
    }
}

@MainActor
private struct M3DRainDebugControls: View {
    @Bindable private var debug = M3DRainDebug.shared
    @State private var expanded = false
    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading,spacing: 12) {
                Toggle("Générer une pluie de test",isOn: $debug.simulated)
                if debug.simulated {
                    Text(verbatim: "PLUIE SIMULÉE · aucune donnée serveur nécessaire")
                        .font(.caption).foregroundStyle(.orange)
                    slider("Quantité simulée",value: $debug.millimetresPerHour,range: 0...100,unit: "mm/h")
                } else {
                    slider("Intensité réelle",value: $debug.intensityMultiplier,range: 0...5,unit: "×")
                    Text(verbatim: "Multiplie la pluie disponible. Une zone sèche reste sèche ; activer la simulation pour créer de la pluie.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                slider("Nombre de traits",value: $debug.density,range: 0...2,unit: "×")
                Text(verbatim: "La quantité modifie les traits et le sol mouillé. Le nombre de traits règle seulement la densité visuelle, jusqu’à 6 144 traits selon les performances.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Essayer une pluie visible") {
                    debug.simulated = true; debug.millimetresPerHour = 10; debug.density = 1.5
                }
                Button("Réinitialiser les curseurs") { debug.reset() }
            }.padding(.vertical,8)
        } label: { Label("Debug de la pluie",systemImage: "ladybug") }
    }
    private func slider(_ title: String,value: Binding<Double>,range: ClosedRange<Double>,unit: String) -> some View {
        VStack(alignment: .leading,spacing: 3) {
            HStack {
                Text(verbatim: title); Spacer(minLength: 4)
                Text(verbatim: String(format: "%.1f %@",value.wrappedValue,unit)).monospacedDigit()
            }.font(.caption)
            Slider(value: value,in: range).accessibilityLabel(Text(verbatim: title))
        }
    }
}
