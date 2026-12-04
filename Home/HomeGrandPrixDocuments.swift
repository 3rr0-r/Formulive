import SwiftUI
import Charts

/// Panneaux des documents FIA de l'aperçu du Grand Prix : l'essentiel est toujours visible, le reste se déplie.
extension HomeGrandPrixOverview {
    typealias FIAPreview = HomeFIADecisions.Preview

    @ViewBuilder func documentPanels(_ documents: FIAPreview) -> some View {
        if documents.heat?.declared == true || documents.rain?.declared == true {
            section("Alertes", "exclamationmark.triangle.fill") {
                if documents.heat?.declared == true { alert("Risque chaleur déclaré", "thermometer.sun.fill", .orange) }
                if documents.rain?.declared == true { alert("Risque de pluie déclaré", "cloud.rain.fill", .cyan) }
            }
        }
        if let tyres = documents.tyres { tyrePanel(tyres) }
        if let energy = documents.energy { energyPanel(energy) }
        if documents.notes != nil || documents.safetyCarTimes != nil {
            rulesPanel(documents.notes, documents.safetyCarTimes?.sc2Sc1MaxTime)
        }
        if let days = documents.timetable?.days, !days.isEmpty { timetablePanel(days) }
        if let entries = documents.entryList?.entries, !entries.isEmpty { entryPanel(entries) }
        if !documents.procedures.isEmpty { papersPanel("Procédures", "list.number", documents.procedures) }
        if !documents.newElements.isEmpty { elementsPanel(documents) }
        if !documents.otherDocuments.isEmpty { papersPanel("Autres documents", "doc.on.doc.fill", documents.otherDocuments) }
        VStack(alignment: .leading, spacing: 8) {
            if documents.failed { failure("Certains documents n'ont pas pu être lus.") }
            note("Résumé automatique des PDF de la FIA : le document officiel fait foi.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func alert(_ title: LocalizedStringKey, _ symbol: String, _ colour: Color) -> some View {
        Label(title, systemImage: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(colour)
    }

    private func more(_ title: LocalizedStringKey, @ViewBuilder content: @escaping () -> some View) -> some View {
        more(Text(title), content: content)
    }

    private func more(_ title: Text, @ViewBuilder content: @escaping () -> some View) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) { content() }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10)
        } label: {
            title.font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                .frame(minHeight: 28)
        }
        .tint(.white)
    }

    // MARK: - Pneus

    private func tyrePanel(_ tyres: FIAPreview.Tyres) -> some View {
        section("Pneus", "circle.circle.fill") {
            // les gommes C1…C6 vont de la plus dure à la plus tendre
            let slicks = tyres.compounds.map(\.compound).filter { $0.hasPrefix("C") }.sorted()
            if slicks.count == 3 {
                HStack(spacing: 10) {
                    tyre("Dure", slicks[0], .white)
                    tyre("Médium", slicks[1], .yellow)
                    tyre("Tendre", slicks[2], .red)
                }
            }
            if let front = tyres.pressures?.front?.slick?.minimumStartPsi, let rear = tyres.pressures?.rear?.slick?.minimumStartPsi {
                line("Pression minimale au départ (avant / arrière)", [psi(front) + " / " + psi(rear) + " psi"])
            }
            if let mandatory = tyres.mandatoryRaceCompounds, !mandatory.isEmpty {
                line("Gommes obligatoires en course", [mandatory.joined(separator: ", ")])
            }
            more("Détails des pneus") {
                if let q3 = tyres.q3Compounds, !q3.isEmpty { line("Gomme imposée en Q3", [q3.joined(separator: ", ")]) }
                if let pressures = tyres.pressures {
                    Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 8) {
                        GridRow {
                            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                            Text("Départ"); Text("En piste"); Text("Carrossage")
                        }
                        .font(.caption2).foregroundStyle(.secondary)
                        pressureRows("Avant", pressures.front)
                        pressureRows("Arrière", pressures.rear)
                    }
                    note("Pressions minimales en psi, carrossage maximal en degrés.")
                }
                ForEach(Array((tyres.notes ?? []).enumerated()), id: \.offset) { _, text in
                    Text(verbatim: "• " + text).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func tyre(_ title: LocalizedStringKey, _ compound: String, _ colour: Color) -> some View {
        VStack(spacing: 5) {
            Text(verbatim: compound).font(.subheadline.weight(.bold))
                .frame(width: 50, height: 50).overlay(Circle().strokeBorder(colour, lineWidth: 5))
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func pressureRows(_ axle: LocalizedStringResource, _ values: FIAPreview.Tyres.Axle?) -> some View {
        let rows: [(LocalizedStringResource, FIAPreview.Tyres.Slick?)] =
            [("Slick", values?.slick), ("Intermédiaire", values?.intermediate), ("Pluie", values?.wet)]
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            if let value = row.1 {
                GridRow {
                    Text(verbatim: localized(axle) + " · " + localized(row.0)).gridColumnAlignment(.leading)
                    Text(verbatim: value.minimumStartPsi.map(psi) ?? "—")
                    Text(verbatim: value.expectedRunningMinPsi.map(psi) ?? "—")
                    Text(verbatim: value.camberLimitDeg.map { $0.formatted(.number.locale(locale)) + "°" } ?? "—")
                }
                .font(.caption).monospacedDigit()
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func localized(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = locale
        return String(localized: resource)
    }

    private func psi(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(1)).locale(locale)) }

    // MARK: - Énergie

    private func energyPanel(_ energy: FIAPreview.Energy) -> some View {
        section("Énergie", "bolt.fill") {
            if let recharge = energy.maximumRechargeMjPerLap {
                line("Recharge maximale par tour (qualifications)", [megajoules(recharge.qualifyingAndSprintQualifying)])
                line("Recharge maximale par tour (course)", [megajoules(recharge.sprintRaceOvertakeInactive)])
                line("Recharge maximale en mode dépassement", [megajoules(recharge.sprintRaceOvertakeActive)])
            }
            more("Graphiques d'énergie") {
                if let recharge = energy.maximumRechargeMjPerLap { rechargeChart(recharge) }
                sectorChart(energy)
                line("Distance à puissance limitée", [energy.powerLimitedDistanceM.map(metres)])
                line("Vitesse de réduction de puissance",
                     [energy.powerReductionRateKwPerS.map { $0.formatted(.number.locale(locale)) + " kW/s" }])
                if let overtake = energy.overtake {
                    line("Détection du mode dépassement", [overtake.detectionM.map(metres), overtake.detectionLoop,
                         overtake.detectionGapS.map { $0.formatted(.number.locale(locale)) + " s" }])
                    line("Activation du mode dépassement", [overtake.activationM.map(metres), overtake.activationLoop])
                }
            }
        }
    }

    @ViewBuilder private func rechargeChart(_ recharge: FIAPreview.Energy.Recharge) -> some View {
        let values: [(LocalizedStringResource, Double?)] = [
            ("Essais libres", recharge.freePractice), ("Qualifications", recharge.qualifyingAndSprintQualifying),
            ("Course", recharge.sprintRaceOvertakeInactive), ("Dépassement", recharge.sprintRaceOvertakeActive),
            ("Tour de sortie", recharge.outLapsOutsideSprintAndRace),
        ]
        let bars = values.compactMap { name, value in value.map { (name: localized(name), value: $0) } }
        if !bars.isEmpty {
            Text("Recharge maximale par tour").font(.caption).foregroundStyle(.secondary)
            Chart(bars, id: \.name) { bar in
                BarMark(x: .value("MJ", bar.value), y: .value("Séance", bar.name))
                    .foregroundStyle(request.theme.primary.mix(with: .white, by: 0.35))
                    .annotation(position: .overlay, alignment: .trailing) {
                        Text(verbatim: megajoules(bar.value) ?? "").font(.caption2.weight(.bold))
                            .foregroundStyle(.black).padding(.trailing, 4)
                    }
            }
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(preset: .extended, position: .leading) { AxisValueLabel() } }
            .frame(height: CGFloat(bars.count) * 32)
        }
    }

    /// Où, sur le tour, la FIA autorise ou limite le déploiement.
    @ViewBuilder private func sectorChart(_ energy: FIAPreview.Energy) -> some View {
        let groups: [(LocalizedStringResource, [FIAPreview.Energy.Sector]?, Color)] = [
            ("Courbe alternative", energy.alternativeCurveSectors, .cyan),
            ("Réduction renforcée", energy.higherReductionSectors, .orange),
            ("Remise à zéro", energy.reductionResetSectors, .green),
        ]
        let rows = groups.filter { !($0.1 ?? []).isEmpty }
        if !rows.isEmpty {
            let length = max((energy.centrelineKm ?? 0) * 1000, rows.flatMap { $0.1 ?? [] }.map(\.endM).max() ?? 0)
            Text("Zones sur le tour (mètres)").font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    ForEach(Array((row.1 ?? []).enumerated()), id: \.offset) { _, sector in
                        BarMark(xStart: .value("Début", sector.startM), xEnd: .value("Fin", sector.endM),
                                y: .value("Zone", localized(row.0)))
                            .foregroundStyle(row.2)
                            .accessibilityLabel(Text(verbatim: sector.sector ?? localized(row.0)))
                    }
                }
            }
            .chartXScale(domain: 0...length, range: .plotDimension(endPadding: 24)) // place au dernier repère
            .chartYAxis { AxisMarks(preset: .extended, position: .leading) { AxisValueLabel() } }
            .frame(height: CGFloat(rows.count) * 40 + 24)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.0).font(.caption.weight(.semibold)).foregroundStyle(row.2)
                    ForEach(Array((row.1 ?? []).enumerated()), id: \.offset) { _, sector in
                        Text(verbatim: [sector.sector, "\(metres(sector.startM)) – \(metres(sector.endM))",
                                        sector.maxReductionKw.map { "\($0.formatted(.number.locale(locale))) kW" },
                                        sector.qualifyingOnly == true ? localized("Qualifications seulement") : nil]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func metres(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0)).locale(locale)) + " m" }

    private func megajoules(_ value: Double?) -> String? {
        value.map { $0.formatted(.number.precision(.fractionLength(0...1)).locale(locale)) + " MJ" }
    }

    // MARK: - Règles du week-end

    private func rulesPanel(_ notes: FIAPreview.Paper?, _ safetyCarTime: String?) -> some View {
        section("Règles du week-end", "flag.fill") {
            line("Vitesse maximale dans la voie des stands",
                 [notes?.pitLaneSpeedLimitKmh.map { "\($0.formatted(.number.locale(locale))) km/h" }])
            line("Temps maximal entre les lignes SC2 et SC1", [safetyCarTime])
            rule("Limites de piste", notes?.trackLimits)
            rule("Ligne de détection", notes?.detectionLine)
            rule("Mode ligne droite", notes?.driverAdjustableBodywork)
            if notes?.startingProcedure?.text != nil {
                more("Procédure de départ") { documentText(notes?.startingProcedure?.text) }
            }
            if let items = notes?.safetyCarProcedures, !items.isEmpty {
                more("Voiture de sécurité") { sections(items) }
            }
            if let items = notes?.sections, !items.isEmpty {
                more("Notes du directeur de course") { sections(items) }
            } else if let text = notes?.text {
                more("Notes du directeur de course") { documentText(text) }
            }
        }
    }

    @ViewBuilder private func rule(_ title: LocalizedStringKey, _ value: FIAPreview.Paper.Rule?) -> some View {
        if let text = value?.text {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                documentText(text)
            }
        }
    }

    private func sections(_ items: [FIAPreview.Paper.Section]) -> some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            more(Text(verbatim: item.title ?? "—")) { documentText(item.text) }
        }
    }

    @ViewBuilder private func documentText(_ text: String?) -> some View {
        if let text {
            Text(verbatim: Self.tidy(text)).font(.caption).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Le texte extrait des PDF garde la mise en page : espaces et lignes vides en trop sont retirés.
    nonisolated static func tidy(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    // MARK: - Horaires, engagés, procédures, moteurs

    private func timetablePanel(_ days: [FIAPreview.Paper.Day]) -> some View {
        section("Horaires officiels", "clock.fill") {
            note("Heure du circuit.")
            ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                more(Text(verbatim: [day.day?.capitalized, day.date].compactMap { $0 }.joined(separator: " · "))) {
                    ForEach(Array((day.entries ?? []).enumerated()), id: \.offset) { _, slot in
                        timedRow([slot.start, slot.end].compactMap { $0 }.joined(separator: "–"), slot.activity)
                    }
                }
            }
        }
    }

    private func timedRow(_ time: String, _ text: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: time).font(.caption.weight(.semibold)).monospacedDigit().frame(width: 84, alignment: .leading)
            Text(verbatim: text ?? "").font(.caption)
        }
        .accessibilityElement(children: .combine)
    }

    private func entryPanel(_ entries: [FIAPreview.Paper.Entrant]) -> some View {
        section("Engagés", "person.3.fill") {
            more("Liste des engagés (\(entries.count))") {
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: [entry.carNumber.map { "#\($0)" }, entry.driver].compactMap { $0 }.joined(separator: " "))
                            .font(.footnote.weight(.semibold))
                        if let team = entry.team { Text(verbatim: team).font(.caption).foregroundStyle(.secondary) }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func papersPanel(_ title: LocalizedStringKey, _ symbol: String, _ documents: [FIAPreview.Named]) -> some View {
        section(title, symbol) {
            ForEach(documents) { document in
                more(Text(verbatim: document.paper.title ?? Self.title(file: document.id))) {
                    if let steps = document.paper.steps, !steps.isEmpty {
                        ForEach(Array(steps.enumerated()), id: \.offset) { _, step in timedRow(step.time ?? "", step.text) }
                    } else {
                        documentText(document.paper.text)
                    }
                }
            }
        }
    }

    /// « 013_self_scrutineering.json » → « Self scrutineering ».
    nonisolated static func title(file: String) -> String {
        let name = (file as NSString).deletingPathExtension.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: #"^\d+\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    private func elementsPanel(_ documents: FIAPreview) -> some View {
        section("Nouveaux éléments moteur", "engine.combustion.fill") {
            more("Voir par pilote") {
                ForEach(documents.elementsByDriver) { driver in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: driver.id).font(.footnote.weight(.semibold))
                        Text(verbatim: driver.parts).font(.caption).foregroundStyle(.secondary)
                    }
                    .monospacedDigit()
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
