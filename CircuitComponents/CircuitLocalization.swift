import Foundation

/// Localization belongs to presentation. Never feed these strings back into
/// session IDs, compound codes, flag parsing, replay history or cache keys.
nonisolated enum CircuitL10n {
    private static let cache = CircuitLocalizationCache()
    /// Optional app preference. "system" follows iOS's per-app language.
    static var language: String {
        UserDefaults.standard.string(forKey: "appLanguage") ?? "system"
    }
    static func locale(language: String) -> Locale {
        Locale(languageCode: Locale.Language(identifier: language.isEmpty || language == "system"
            ? (Locale.preferredLanguages.first ?? "en") : language).languageCode)
    }
    static var currentLocale: Locale { locale(language: language) }

    private static func bundle(language: String) -> Bundle {
        guard !language.isEmpty, language != "system" else { return .main }
        if let stored = cache.bundles.object(forKey: language as NSString) { return stored }
        let available = Bundle.main.localizations.filter { $0 != "Base" }
        let preferred = Bundle.preferredLocalizations(from: available, forPreferences: [language]).first ?? "en"
        let result = Bundle.main.path(forResource: preferred, ofType: "lproj")
            .flatMap(Bundle.init(path:)) ?? .main
        cache.bundles.setObject(result, forKey: language as NSString)
        return result
    }

    static func text(_ value: String) -> String {
        guard !value.isEmpty else { return value }
        if keys.contains(value) { return translated(value) }
        // Multi-part presentation strings remain raw in their data models.
        // Translate their independent labels without touching names or numbers.
        if value.contains(" · ") {
            return value.components(separatedBy: " · ").map(text).joined(separator: " · ")
        }
        if value.hasSuffix("*"), keys.contains(String(value.dropLast())) {
            return translated(String(value.dropLast())) + "*"
        }
        if value.hasPrefix("DEBUG · ") {
            return "DEBUG · " + text(String(value.dropFirst(8)))
        }
        if value.hasPrefix("Two-lap aggregate: ") {
            return format("Two-lap aggregate: %@", String(value.dropFirst(19)))
        }
        if value.hasPrefix("Qualifying: ") {
            return format("%@: %@", text("Qualifying"), String(value.dropFirst(12)))
        }
        if value.hasPrefix("Corner "), let number = Int(value.dropFirst(7)) {
            return format("Turn %lld", number)
        }
        // Error context is localized; the diagnostic detail stays verbatim.
        if let split = value.range(of: ": ") {
            let title = String(value[..<split.lowerBound])
            if ["Laps", "Gaps", "Telemetry", "Tyres", "Pit stops"].contains(title) {
                return format("%@: %@", text(title), String(value[split.upperBound...]))
            }
        }
        return value
    }

    private static func translated(_ key: String) -> String {
        let code = language
        let identity = (code + "\u{1F}" + key) as NSString
        if let stored = cache.strings.object(forKey: identity) { return stored as String }
        let result = bundle(language: code).localizedString(forKey: key, value: key, table: "Localizable")
        cache.strings.setObject(result as NSString, forKey: identity)
        return result
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: translated(key), locale: currentLocale, arguments: arguments)
    }

    static func laps(_ count: Int) -> String {
        String(localized: "\(count) laps", table: "Localizable", bundle: bundle(language: language), locale: currentLocale)
    }
    static func trackLimits(_ count: Int) -> String {
        String(localized: "\(count) track limits", table: "Localizable", bundle: bundle(language: language), locale: currentLocale)
    }
    static func wins(_ count: Int) -> String {
        String(localized: "\(count) wins", table: "Localizable", bundle: bundle(language: language), locale: currentLocale)
    }
    static func poles(_ count: Int) -> String {
        String(localized: "\(count) pole positions", table: "Localizable", bundle: bundle(language: language), locale: currentLocale)
    }
    static func pitStops(_ count: Int) -> String {
        String(localized: "\(count) pit stops", table: "Localizable", bundle: bundle(language: language), locale: currentLocale)
    }
    static func sectors(_ count: Int) -> String {
        String(localized: "\(count) sectors", table: "Localizable", bundle: bundle(language: language), locale: currentLocale)
    }
    static func compound(_ raw: String) -> String {
        let key = ["S": "SOFT", "M": "MEDIUM", "H": "HARD", "I": "INTERMEDIATE", "W": "WET"][raw.uppercased()] ?? raw.uppercased()
        return keys.contains(key) ? text(key) : raw
    }
    static func decisionReason(_ raw: String) -> String {
        raw.components(separatedBy: " · ").map { part in
            if let key = reasonKeys[part.uppercased()] { return text(key) }
            if part.hasPrefix("At Turn "), let number = Int(part.dropFirst(8)) { return format("Turn %lld", number) }
            if part.hasPrefix("Turn "), let number = Int(part.dropFirst(5)) { return format("Turn %lld", number) }
            if part.hasPrefix("Lap "), let number = Int(part.dropFirst(4)) { return format("Lap %lld", number) }
            return text(part)
        }.joined(separator: " · ")
    }
    static func decisionStatus(_ raw: String) -> String {
        if raw.hasSuffix("s penalty"), let seconds = Int(raw.dropLast(9)) {
            return format("%llds penalty", seconds)
        }
        return text(raw)
    }
    static func alertMessage(_ raw: String) -> String {
        if raw.hasPrefix("+"), raw.hasSuffix("s pending penalty"),
           let seconds = Int(raw.dropFirst().dropLast(17)) {
            return format("+%llds pending penalty", seconds)
        }
        // The complete official message is retained in its original language.
        return text(raw)
    }

    private static let reasonKeys: [String: String] = [
        "CAUSING A COLLISION": "Causing A Collision",
        "FORCING ANOTHER DRIVER OFF THE TRACK": "Forcing Another Driver Off The Track",
        "LEAVING THE TRACK AND GAINING AN ADVANTAGE": "Leaving The Track And Gaining An Advantage",
        "UNSAFE RELEASE": "Unsafe Release", "IMPEDING": "Impeding",
        "SPEEDING IN THE PIT LANE": "Speeding In The Pit Lane",
        "FALSE START": "False Start", "OVERTAKING UNDER YELLOW FLAGS": "Overtaking Under Yellow Flags",
        "COLLISION": "Collision", "TRACK LIMITS": "Track limits"
    ]
    // Generated from the accompanying catalogue; unknown server text is literal.
    private static let keys: Set<String> = [
        "Downloading starting grid…",
        "Grid box placement is approximate.",
        "Starting grid unavailable for this session.",
        "Starting grid: circuit geometry unavailable.",
        "F1Model.usdz / F1Model.obj unavailable.",
        "Starting grid: invalid car model.",

        "Close", "Lighting time", "Automatic time", "Custom time", "Lighting time (UTC)", "Solar noon", "Changes the lighting only. Replay time is unchanged. Times are UTC.",
        "Realistic sunlight", "Buildings hide the track", "Enabled", "Disabled", "Solar coordinates unavailable. Standard lighting is kept.",
        "Downloading…", "Preparing…",
        "Downloaded data",
        "Language and units",
        "Storage",
        "Low animation",
        "Circuit maps",
        "Race data",
        "Temporary data",
        "Turns off animations across the app.",
        "Time zone",
        "Automatic",
        "Times shown in the app follow this choice. Automatic uses the device time zone.",
        "JSON data",
        "2D maps",
        "3D maps",
        "Catalogues and versions",
        "Network cache",
        "Timing and HTTP responses",
        "Temporary cache",
        "Kept on this device",
        "Total downloaded",
        "Local data is used immediately. Updates are checked in the background at launch.",
        "No downloaded data",
        "Delete",
        "Cancel",
        "Delete this category",
        "Delete all downloaded data",
        "All downloaded data",
        "Delete downloaded data?",
        "Deleted files are downloaded again when needed. An internet connection may be required. Settings are kept.",
        "Storage error",
        "OVERTAKE · EST.",
        "Overtake Mode (estimated)",
        "Estimated available",
        "Estimated unavailable",
        "Estimate latched at the last OT D crossing, not actual activation.",
        "Grid",
        "Units",
        "Distance and speed",
        "Distance",
        "Speed",
        "Temperature",
        "About",
        "Version",
        "Unit preview",
        "Kilometres (km, km/h)",
        "Miles (mi, mph)",
        "Celsius (°C)",
        "Fahrenheit (°F)",
        "Language changes apply immediately.",
        "Your choices are saved automatically.",
        "%.1f s behind after stops",
        "%.3f s/lap",
        "%@ (%lld)",
        "%@ · Standings",
        "%@ · Weekend tires",
        "%@: %@",
        "%lld laps",
        "%lld pit stops",
        "%lld pole positions",
        "%lld sectors",
        "%lld track limits",
        "%lld track limits. %@",
        "%lld wins",
        "%llds penalty",
        "* Time set on a previous layout. Use the Layouts button in the top-right corner to hide these entries.",
        "+%lld seconds pending penalty",
        "+%llds pending penalty",
        "0 laps · not observed",
        "10–15 lap reference",
        "15–25 lap reference",
        "25–50+ lap reference",
        "AHEAD",
        "AVAILABLE",
        "Adjust driver follow zoom",
        "Adjust playback speed",
        "Age %lld → %lld · +%lld laps",
        "Age unavailable",
        "Ahead after pit stops",
        "All layouts",
        "Anticlockwise",
        "App CPU: %.1f %% (1 core)",
        "App CPU: unavailable",
        "App CPU: — (100% = 1 core)",
        "App RAM: %.1f MB · %.1f %% of device",
        "App RAM: unavailable",
        "App RAM: —",
        "Server unavailable: %@",
        "BEHIND",
        "BRAKE",
        "Back one minute",
        "Black and white flag",
        "CODE %lld",
        "Calibration transform unavailable.",
        "Cancel",
        "Car #%lld",
        "Cars %@",
        "Cars: %.1f min available",
        "Causing A Collision",
        "Chequered flag",
        "Chinese (Simplified)",
        "Choose a circuit",
        "Circuit",
        "Circuit type",
        "Circuit: %.0f/s · target %.0f Hz",
        "Circuit: %@",
        "Circuit: — updates/s",
        "Clockwise",
        "Close",
        "Close driver telemetry",
        "Close playback controls",
        "Collapse driver information and close telemetry",
        "Collapse followed driver information",
        "Collision",
        "Connect to the server to download the latest circuits.",
        "Constructor unavailable",
        "Constructor wins",
        "Control Line",
        "Corners",
        "Current layout only",
        "Debug placeholder",
        "Direction",
        "Display",
        "Displayed information",
        "Disqualified",
        "Done",
        "Double yellow flag",
        "Drive-through penalty",
        "Driver %@ · %lld shared laps",
        "Driver follow zoom",
        "Driver list unavailable on the local server.",
        "Driver race information",
        "Driver unavailable",
        "Driver wins",
        "Driver: %@",
        "Drivers",
        "ENGINE",
        "ESTIMATED STANDINGS",
        "Earlier usage could not be matched.",
        "English",
        "Error loading %@: %@",
        "Error loading the circuit list: %@",
        "Estimated set matching · age in laps, not measured wear.",
        "Expand circuit information",
        "Expand followed driver information",
        "Expand standings",
        "FOLLOWING",
        "FP1",
        "FP2",
        "FP3",
        "False Start",
        "Fastest pole time on the current layout. Poles on previous layouts remain listed below with an asterisk.",
        "Filter pole positions by layout",
        "Filter standings information",
        "First GP",
        "Follow %@",
        "Forcing Another Driver Off The Track",
        "Forward one minute",
        "French",
        "GEAR",
        "Gaining on %@",
        "Gap",
        "Gaps",
        "Gear %@",
        "German",
        "Green flag",
        "HARD",
        "Hide circuit controls",
        "Historical dry allocation varies by driver; only observed dry sets are listed.",
        "History",
        "History unavailable",
        "Home",
        "Hybrid",
        "INTERMEDIATE",
        "If %@ stays out",
        "If %@ stays out for %@",
        "Impeding",
        "Incidents",
        "Incomplete archive: %@",
        "Interval",
        "Italian",
        "Japanese",
        "L%lld · average of %lld previous laps",
        "LEADER",
        "LIVE",
        "Language",
        "Lap",
        "Lap %lld",
        "Lap time deleted",
        "Laps",
        "Last lap",
        "Last lap / stint",
        "Last lap · L%lld",
        "Layout preview: fictional drivers, standings and values.",
        "Layouts",
        "Leader",
        "Leaving The Track And Gaining An Advantage",
        "Length",
        "Loading",
        "Live connection lost",
        "Loading car positions",
        "Loading circuit",
        "Loading sessions",
        "Loading sessions…",
        "Loading standings…",
        "Loading weekend…",
        "Local data service access denied.",
        "Local data service unavailable (HTTP %lld).",
        "Losing to %@",
        "Low Drag",
        "MEDIUM",
        "MORE INFOS",
        "Mini-sector %lld: %@",
        "Missing times are left blank. Early 2005 qualifying used a two-lap aggregate; those values are identified separately.",
        "More",
        "Most constructor wins",
        "Most driver wins",
        "Most pole positions",
        "Multiple circuits match the requested calibration.",
        "N/A",
        "Name",
        "No positions available for this session.",
        "No action",
        "No active penalty",
        "No active racing incident.",
        "No data",
        "No further action",
        "No further investigation",
        "No investigation necessary",
        "No match for this circuit in circuitinfos.json.",
        "No pole positions available for this layout.",
        "No positions available at this time.",
        "No racing incidents or decisions at this time.",
        "No results found.",
        "No sessions available",
        "No track-limit decisions at this time.",
        "None",
        "Not investigated",
        "Noted",
        "OFF",
        "ON",
        "OPEN",
        "Observed beyond reference allocation.",
        "One of several sets with the same age (estimated).",
        "Overtake",
        "Overtaking Under Yellow Flags",
        "Overview",
        "PREVIEW · FICTIONAL DATA",
        "Pace vs driver ahead",
        "Pace vs driver behind",
        "Pause",
        "Penalty",
        "Penalty served",
        "Permanent",
        "Pit stops",
        "Play session",
        "Playback controls",
        "Playback speed",
        "Podium data is unavailable. Add the updated circuitinfos.json to the project.",
        "Pole determined by the sprint",
        "Pole position history",
        "Pole position lap record",
        "Pole position lap record · current layout",
        "Pole positions",
        "Pole time unavailable",
        "Portuguese (Brazil)",
        "Position",
        "Position in the session",
        "Potential undercut",
        "Potential undercut risk",
        "Practice 1",
        "Practice 2",
        "Practice 3",
        "Preview — fictional data",
        "Previous layout",
        "Previous layout · %@",
        "Projection · %@",
        "Qualifying",
        "RACE",
        "REPLAY",
        "Race",
        "Race decisions",
        "Race distance",
        "Race incident",
        "Races",
        "Races held",
        "Racing incidents",
        "Recorded time",
        "Red flag",
        "Reinstated",
        "Remaining —",
        "Reported",
        "Reprimand",
        "Retry",
        "Retry positions",
        "Return to live",
        "Return to the timeline",
        "Russian",
        "SECTORS",
        "SOFT",
        "SPEED",
        "Safety car",
        "Sector %lld : %@",
        "Sectors",
        "Session dates unavailable.",
        "Session standings",
        "Set %@",
        "Set %lld",
        "Set as live time",
        "Settings",
        "Shared result",
        "Show circuit controls",
        "Show details",
        "Show driver telemetry",
        "Spanish",
        "Speed Trap",
        "Speeding In The Pit Lane",
        "Sprint",
        "Sprint Qualifying",
        "Standings",
        "Stint",
        "Stint %lld",
        "Straight Mode",
        "Street",
        "Reloading this session from the server.",
        "System language",
        "THROTTLE",
        "Tap to close telemetry",
        "Team unavailable",
        "Teams",
        "Telemetry",
        "The B-spline data for %@ are invalid.",
        "Tied",
        "Tied · %@",
        "Time",
        "Tire",
        "Tire / Tire age",
        "Tire age",
        "To be investigated",
        "Track limits",
        "Turn %lld",
        "Two-lap aggregate: %@",
        "Tyre compound %@",
        "Tyres",
        "UI ≈ %.0f fps · 5%% low %.0f · max %.0f ms",
        "UI: — fps",
        "Unable to load circuitinfos.json: %@",
        "Unable to load strategy forecasts over HTTP.",
        "Unable to read calibrations: %@",
        "Unavailable values are shown as a dash.",
        "Under investigation",
        "Under review",
        "Undercut opportunity",
        "Undercut risk",
        "Unknown stint",
        "Unobserved sets start at 0 laps. These are initial allocations, including tires later returned; availability is not known. Lifespan references vary with circuit, weather and driving.",
        "Unsafe Release",
        "Virtual safety car",
        "WET",
        "Waiting for data",
        "Waiting for telemetry at the replay cursor",
        "Warning",
        "Weekend history unavailable with the current source.",
        "Weekend history unavailable: %@",
        "Weekend tyre sets",
        "World Championship Grands Prix at this circuit. Sprint races are excluded. Constructors use their names at the time.",
        "World Championship · %@",
        "Year",
        "Yellow flag",
        "ahead",
        "behind",
        "best lap gap",
        "circuitinfos.json does not contain any circuits.",
        "circuitinfos.json was not found. Check its target membership and Copy Bundle Resources.",
        "estimated gap to followed driver",
        "estimated on-track gap",
        "estimated to car ahead",
        "fia_calibration.json is not yet available locally.",
        "fia_circuits.json does not contain any circuits.",
        "fia_circuits.json was not found.",
        "fitted",
        "gap to followed driver",
        "indicative utilization",
        "neutral",
        "new at fit",
        "no improvement",
        "paused",
        "personal best sector",
        "poles",
        "practice 1",
        "practice 2",
        "practice 3",
        "recorded starting order",
        "remaining",
        "session best sector",
        "sprint qualifying",
        "sprint shootout",
        "starting grid",
        "to car ahead",
        "unknown",
        "used at fit",
        "waiting",
        "wins",
    ]
}

private nonisolated final class CircuitLocalizationCache: @unchecked Sendable {
    let strings = NSCache<NSString, NSString>()
    let bundles = NSCache<NSString, Bundle>()
    init() {
        strings.countLimit = 4096
        bundles.countLimit = 16
    }
}
