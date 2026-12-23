import Foundation

/// Which Open-Meteo model serves a place, and the rough sun geometry the path forecast is laid out with
/// (open-meteo-path.js).
public enum OpenMeteoModels {
    /// Model used where the chosen one ends: consistent at every level for 16 days, everywhere.
    public static let fallbackModel = "gfs_seamless"

    /// Canada, as a rough outline (lon, lat).
    static let canada: [[Double]] = [
        [-141, 84], [-141, 60.3], [-139, 60], [-137.5, 59], [-135.5, 59.8], [-133.4, 58.4], [-131, 56],
        [-130, 55.3], [-130.6, 54.7], [-128, 52], [-125, 48.4], [-123.25, 48.25], [-123.2, 48.75],
        [-123, 49], [-95.15, 49], [-95.15, 49.38], [-94.6, 48.7], [-93, 48.6], [-90.8, 48.2], [-89.4, 48],
        [-88.3, 48.3], [-84.8, 46.9], [-84.4, 46.5], [-84, 46.2], [-83.5, 46], [-82.4, 45.3], [-82.42, 43],
        [-82.5, 42.6], [-82.9, 42.35], [-83.06, 42.31], [-83.13, 42.2], [-83.15, 42.05], [-82.5, 41.7], [-81, 42.25], [-79.8, 42.5], [-78.9, 42.9], [-79.05, 43.2],
        [-79.2, 43.45], [-78, 43.6], [-76.8, 43.6], [-76.3, 44.2], [-75.4, 44.8], [-74.7, 45], [-71.5, 45],
        [-71.1, 45.3], [-70.6, 45.5], [-70.2, 46.2], [-70, 46.7], [-69.2, 47.45], [-68.3, 47.35],
        [-67.8, 47.07], [-67.8, 45.7], [-67.4, 45.6], [-67, 44.9], [-66.5, 44], [-60, 41], [-50, 45],
        [-52, 60], [-64, 60.5], [-73, 76], [-60, 82.5], [-60, 84],
    ]

    static func inPolygon(_ lat: Double, _ lon: Double, _ poly: [[Double]]) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let xi = poly[i][0], yi = poly[i][1], xj = poly[j][0], yj = poly[j][1]
            if (yi > lat) != (yj > lat) && lon < (xj - xi) * (lat - yi) / (yj - yi) + xi { inside.toggle() }
            j = i
        }
        return inside
    }

    public struct Region: Sendable {
        public let name: String
        public let model: String
        public let test: @Sendable (Double, Double) -> Bool
    }

    /// Where each model is used, first match wins (MODEL_REGIONS).
    public static let regions: [Region] = [
        Region(name: "Israel and neighbours", model: "icon_seamless") { lat, lon in lat >= 29 && lat <= 34.8 && lon >= 33 && lon <= 36.8 },
        Region(name: "Canada", model: "gem_seamless") { lat, lon in inPolygon(lat, lon, canada) },
        Region(name: "Europe (ICON-EU area)", model: "icon_seamless") { lat, lon in lat >= 29.5 && lat <= 70.5 && lon >= -23.5 && lon <= 62.5 },
    ]

    /// The Open-Meteo model to use for an observer (`chooseOpenMeteoModel`).
    public static func choose(_ lat: Double, _ lon: Double) -> String {
        regions.first { $0.test(lat, lon) }?.model ?? fallbackModel
    }

    static let hrrrBox = (south: 21.0, north: 53.0, west: -135.0, east: -60.0)
    static let hrrrHours = 48.0

    /// The sunset-air coefficients for one event's air, or nil (sunrise, or a model not fitted).
    public static func sunsetAirModel(_ name: String, event: SolarEvent, lat: Double, lon: Double, t: Double, fetchedAt: Double) -> String? {
        guard event == .sunset else { return nil }
        if name == "gfs_global" || name == "gfs025" { return "gfs" }
        if name == "icon_seamless" { return "icon" }
        if name == "gem_seamless" { return "gem" }
        guard name == "gfs_seamless" else { return nil }
        let hrrr = lat >= hrrrBox.south && lat <= hrrrBox.north && lon >= hrrrBox.west && lon <= hrrrBox.east
        return hrrr && t < fetchedAt + hrrrHours * 3_600_000 ? "hrrr" : "gfs"
    }

    // ── rough sun geometry (enough to place the profiles) ──

    static let deg = Double.pi / 180
    static let rEarth = 6_371_008.8

    /// Point at distance dM along azimuth azDeg (great circle).
    static func destination(_ lat: Double, _ lon: Double, _ azDeg: Double, _ dM: Double) -> (Double, Double) {
        let d = dM / rEarth, p1 = lat * deg, l1 = lon * deg, a = azDeg * deg
        let p2 = asin(sin(p1) * cos(d) + cos(p1) * sin(d) * cos(a))
        let l2 = l1 + atan2(sin(a) * sin(d) * cos(p1), cos(d) - sin(p1) * sin(p2))
        return (p2 / deg, (l2 / deg + 540).truncatingRemainder(dividingBy: 360) - 180)
    }

    /// How often eventTime takes the Sun's place again at the time found (the website's EVENT_PASSES).
    private static let EVENT_PASSES = 3

    /// The Sun's declination and the equation of time (how far the sundial is ahead of the clock), both deg, low precision
    /// (Astronomical Almanac: 0.01 deg, 0.1 min).
    static func sunAt(_ ms: Double) -> (dec: Double, ahead: Double) {
        let n = ms / 86_400_000 - 10957.5
        let g = (357.529 + 0.98560028 * n) * deg
        let q = 280.459 + 0.98564736 * n
        let L = (q + 1.915 * sin(g) + 0.020 * sin(2 * g)) * deg
        let ra = atan2(cos(23.439 * deg) * sin(L), cos(L)) / deg
        let ahead = ((q - ra).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180
        return (asin(sin(23.439 * deg) * sin(L)) / deg, ahead)
    }

    /// Azimuth of sunrise / sunset (deg east of north), to ~0.5 deg.
    public static func eventAzimuth(_ lat: Double, _ ms: Double, _ event: SolarEvent) -> Double {
        let c = max(-1, min(1, sin(sunAt(ms).dec * deg) / cos(lat * deg)))
        let a = acos(c) / deg
        return event == .sunrise ? a : 360 - a
    }

    /// Sunrise / sunset (epoch ms) over a flat horizon, to a few seconds, as the server reckons it for its profiles (sun_event); NaN
    /// if the Sun doesn't rise or set.
    public static func eventTime(_ date: PlainDate, _ lat: Double, _ lon: Double, _ event: SolarEvent) -> Double {
        let noon = UTCCalendar.epochMs(date.year, date.month, date.day, 12) - lon / 15 * 3_600_000
        var t = noon
        for _ in 0..<EVENT_PASSES {
            let (dec, ahead) = sunAt(t), d = dec * deg
            let cosH = (sin(-0.833 * deg) - sin(lat * deg) * sin(d)) / (cos(lat * deg) * cos(d))
            if cosH < -1 || cosH > 1 { return .nan }
            let H = acos(cosH) / deg
            t = noon + ((event == .sunrise ? -H : H) - ahead) / 15 * 3_600_000
        }
        return t
    }

    /// How many whole UTC days before now's (0 or 1) a request needs, for its days to begin with the place's own today: today's
    /// sunrise is on the UTC day before in the east (Australia's mornings), and in the west once UTC's midnight has passed (America's
    /// evenings). Yesterday is not asked for: every point of the paths counts against Open-Meteo's limit, more so past two weeks of
    /// days. Today is the earlier of the day by the Sun at the place and by the phone's clock, which part around midnight.
    static func pastDays(_ lat: Double, _ lon: Double, nowMs: Double, phone: TimeZone = .current) -> Int {
        let dayMs = 86_400_000.0
        func day(_ offsetMs: Double) -> Int { Int(((nowMs + offsetMs) / dayMs).rounded(.down)) }
        let sunMs = lon / 15 * 3_600_000
        let today = min(day(sunMs), day(Double(phone.secondsFromGMT(for: Date(timeIntervalSince1970: nowMs / 1000))) * 1000))
        let sunrise = eventTime(PlainDate(epochDay: today), lat, lon, .sunrise)
        // no sunrise that day: from the day's start by the Sun
        let from = sunrise.isFinite ? sunrise : Double(today) * dayMs - sunMs
        return (from / dayMs).rounded(.down) < (nowMs / dayMs).rounded(.down) ? 1 : 0
    }
}

/// JS's `%` (the sign of the dividend).

