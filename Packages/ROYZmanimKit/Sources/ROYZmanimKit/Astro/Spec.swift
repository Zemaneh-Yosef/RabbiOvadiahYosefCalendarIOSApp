// Spec.swift — the plain data the ROYZmanim calculator consumes, mirroring the website's JS objects
// (royzmanim-spa-corrections.js AtmosphereSpec / PathProfile / HorizonSet, star-nightfall.js HazeData,
// refraction-snapshot.js Normals, climate-envelope.js ClimateEnvelope). Field names are the JS (and the
// refraction server's JSON) names, so server answers decode straight into these types.
//
// Stability: other code (the data layer) builds on these types. Change additively only.

import Foundation

// MARK: - Dates and events

/// 'sunrise' | 'sunset'.
public enum SolarEvent: String, Codable, Sendable, Hashable, CaseIterable {
    case sunrise, sunset
}

/// A civil (ISO) calendar date, as the JS Temporal.PlainDate the providers receive. Encodes as "YYYY-MM-DD".
public struct PlainDate: Codable, Sendable, Hashable, Comparable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public var day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year; self.month = month; self.day = day
    }

    /// Parses "YYYY-MM-DD" (a leading '-' or '+' year sign is allowed).
    public init?(string: String) {
        var s = Substring(string)
        var sign = 1
        if s.first == "-" { sign = -1; s = s.dropFirst() } else if s.first == "+" { s = s.dropFirst() }
        let parts = s.split(separator: "-")
        guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        self.init(year: sign * y, month: m, day: d)
    }

    public static func isLeap(_ y: Int) -> Bool { (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 }

    /// 1-based day of the year (Temporal's dayOfYear).
    public var dayOfYear: Int {
        let cum = [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334]
        return cum[month - 1] + day + (month > 2 && PlainDate.isLeap(year) ? 1 : 0)
    }

    /// Days in this date's month.
    public var daysInMonth: Int {
        switch month {
        case 2: return PlainDate.isLeap(year) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// Days since 1970-01-01 (proleptic Gregorian).
    public var epochDay: Int {
        // Howard Hinnant's days_from_civil
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    public init(epochDay z0: Int) {
        let z = z0 + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        self.init(year: yoe + era * 400 + (m <= 2 ? 1 : 0), month: m, day: d)
    }

    public func adding(days: Int) -> PlainDate { PlainDate(epochDay: epochDay + days) }

    public var description: String {
        let y = year < 0 ? "-" + String(format: "%06d", -year) : (year > 9999 ? "+" + String(format: "%06d", year) : String(format: "%04d", year))
        return y + String(format: "-%02d-%02d", month, day)
    }

    public static func < (a: PlainDate, b: PlainDate) -> Bool { a.epochDay < b.epochDay }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let s = try c.decode(String.self)
        guard let d = PlainDate(string: s) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "not a YYYY-MM-DD date: \(s)")
        }
        self = d
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

// MARK: - Atmosphere

/// One level of a weather-model column (JS ProfileLevel): h m above sea level, t C, p hPa;
/// td dew point (C) or rh relative humidity (%), used only with humidity on.
public struct ProfileLevel: Codable, Sendable, Hashable {
    public var h: Double
    public var t: Double
    public var p: Double
    public var td: Double?
    public var rh: Double?

    public init(h: Double, t: Double, p: Double, td: Double? = nil, rh: Double? = nil) {
        self.h = h; self.t = t; self.p = p; self.td = td; self.rh = rh
    }
}

/// A weather-model column at a distance along the Sun's azimuth (JS PathProfile / the server's ServerProfile).
/// water: the column stands over water; skinC: the water's surface temperature (sea surface layer, off by default).
public struct PathProfile: Codable, Sendable, Hashable {
    public var distanceKm: Double
    public var water: Bool?
    public var skinC: Double?
    public var levels: [ProfileLevel]

    public init(distanceKm: Double, water: Bool? = nil, skinC: Double? = nil, levels: [ProfileLevel]) {
        self.distanceKm = distanceKm; self.water = water; self.skinC = skinC; self.levels = levels
    }
}

/// The air for one sunrise or sunset (JS AtmosphereSpec), one of two shapes:
///  - surface air: `temperatureC` (required for this shape), `pressureMb` (default: the standard pressure at
///    heightM), `heightM` (the height the values apply at; default the observer's real height), optional
///    `dewPointC` / `relativeHumidity` (used only with humidity on), `source` ('forecast' | 'normals' | ...,
///    display only);
///    path air may carry `source` too: the server's 'forecast' or 'climatology-…' (airIsPath reads it);
///  - path air: `path` (columns at increasing distances along the Sun's azimuth, the first at or near the
///    observer) and an optional cache `key`.
/// JS tells them apart by whether the `path` key is present; here by `path != nil` (`isPath`).
public struct AtmosphereSpec: Codable, Sendable, Hashable {
    public var temperatureC: Double?
    public var pressureMb: Double?
    public var heightM: Double?
    public var dewPointC: Double?
    public var relativeHumidity: Double?
    public var source: String?
    public var path: [PathProfile]?
    public var key: String?

    public init(temperatureC: Double? = nil, pressureMb: Double? = nil, heightM: Double? = nil,
                dewPointC: Double? = nil, relativeHumidity: Double? = nil, source: String? = nil,
                path: [PathProfile]? = nil, key: String? = nil) {
        self.temperatureC = temperatureC; self.pressureMb = pressureMb; self.heightM = heightM
        self.dewPointC = dewPointC; self.relativeHumidity = relativeHumidity; self.source = source
        self.path = path; self.key = key
    }

    /// Surface air: one temperature (and optionally pressure / height / moisture).
    public static func surface(temperatureC: Double, pressureMb: Double? = nil, heightM: Double? = nil,
                               dewPointC: Double? = nil, relativeHumidity: Double? = nil,
                               source: String? = nil) -> AtmosphereSpec {
        AtmosphereSpec(temperatureC: temperatureC, pressureMb: pressureMb, heightM: heightM,
                       dewPointC: dewPointC, relativeHumidity: relativeHumidity, source: source)
    }

    /// Air along the path (weather-model columns).
    public static func path(_ profiles: [PathProfile], key: String? = nil) -> AtmosphereSpec {
        AtmosphereSpec(path: profiles, key: key)
    }

    /// JS `'path' in spec`.
    public var isPath: Bool { path != nil }
}

/// Where the provider is asked for (JS passes the calculator's GeoLocation; providers and the guard read only
/// its latitude, longitude and elevation).
public struct ProviderPlace: Codable, Sendable, Hashable {
    public var latitude: Double
    public var longitude: Double
    public var elevation: Double

    public init(latitude: Double, longitude: Double, elevation: Double = 0) {
        self.latitude = latitude; self.longitude = longitude; self.elevation = elevation
    }
}

/// JS AtmosphereProvider: (date, event, geo?) => AtmosphereSpec | null. Asked separately for sunrise and
/// sunset. `isClimatology` marks a monthlyClimate provider (JS `provider.climatology = true`): chainProviders
/// checks the other sources' air against it.
public protocol AtmosphereProvider: Sendable {
    func atmosphere(on date: PlainDate, event: SolarEvent, at place: ProviderPlace?) -> AtmosphereSpec?
    var isClimatology: Bool { get }
    /// The place's average air (its monthly averages), which stands in for a forecast that gives no visible sunrise; nil: none, and
    /// standard air does.
    var monthly: AtmosphereProvider? { get }
    /// The air a date's visible sunrise (sunset) over a horizon set is seen through, along the path from the vantage point it is seen
    /// from that day, which can be kilometres from the person; nil: none of its own, and it has the place's (`atmosphere`).
    func visibleAir(on date: PlainDate, event: SolarEvent) -> AtmosphereSpec?
}

public extension AtmosphereProvider {
    var isClimatology: Bool { false }
    var monthly: AtmosphereProvider? { nil }
    func visibleAir(on date: PlainDate, event: SolarEvent) -> AtmosphereSpec? { nil }
}

/// A provider from a closure.
public struct ClosureAtmosphereProvider: AtmosphereProvider {
    public let isClimatology: Bool
    private let body: @Sendable (PlainDate, SolarEvent, ProviderPlace?) -> AtmosphereSpec?

    public init(climatology: Bool = false, _ body: @escaping @Sendable (PlainDate, SolarEvent, ProviderPlace?) -> AtmosphereSpec?) {
        self.isClimatology = climatology
        self.body = body
    }

    public func atmosphere(on date: PlainDate, event: SolarEvent, at place: ProviderPlace?) -> AtmosphereSpec? {
        body(date, event, place)
    }
}

/// Provider results for a date range, keyed "YYYY-MM-DD|sunrise" / "YYYY-MM-DD|sunset"
/// (refraction-snapshot.js ProviderSnapshot). Plain JSON.
public typealias ProviderSnapshot = [String: AtmosphereSpec]

/// A provider over a ProviderSnapshot (refraction-snapshot.js providerFromSnapshot).
public struct SnapshotAtmosphereProvider: AtmosphereProvider {
    public let snapshot: ProviderSnapshot
    public init(_ snapshot: ProviderSnapshot) { self.snapshot = snapshot }
    public static func key(_ date: PlainDate, _ event: SolarEvent) -> String { "\(date)|\(event.rawValue)" }
    public func atmosphere(on date: PlainDate, event: SolarEvent, at place: ProviderPlace?) -> AtmosphereSpec? {
        snapshot[Self.key(date, event)]
    }
}

/// Monthly climate normals for a place (refraction-snapshot.js Normals; monthlyClimate's input): 12 values
/// each, January first. minC = mean daily minimum (used at sunrise), meanC = mean temperature (sunset).
/// heightM: the height they were measured at (else the observer's). Dew points only with humidity on.
public struct ClimateNormals: Codable, Sendable, Hashable {
    public var minC: [Double]
    public var meanC: [Double]
    public var pressureMb: Double?
    public var heightM: Double?
    public var sunriseDewC: [Double]?
    public var sunsetDewC: [Double]?

    public init(minC: [Double], meanC: [Double], pressureMb: Double? = nil, heightM: Double? = nil,
                sunriseDewC: [Double]? = nil, sunsetDewC: [Double]? = nil) {
        self.minC = minC; self.meanC = meanC; self.pressureMb = pressureMb; self.heightM = heightM
        self.sunriseDewC = sunriseDewC; self.sunsetDewC = sunsetDewC
    }
}

/// The refraction server's climate envelope for a 5-degree cell (/v1/climate-envelope; climate-envelope.js).
public struct ClimateEnvelope: Codable, Sendable, Hashable {
    public struct Cell: Codable, Sendable, Hashable {
        public var south: Double
        public var west: Double
        public var res: Double
        public init(south: Double, west: Double, res: Double) { self.south = south; self.west = west; self.res = res }
    }
    public struct SeaLevel: Codable, Sendable, Hashable {
        public var min: [Double]
        public var max: [Double]
        public init(min: [Double], max: [Double]) { self.min = min; self.max = max }
    }
    public var cell: Cell
    public var seaLevelC: SeaLevel
    public var lapseKPerM: Double

    public init(cell: Cell, seaLevelC: SeaLevel, lapseKPerM: Double) {
        self.cell = cell; self.seaLevelC = seaLevelC; self.lapseKPerM = lapseKPerM
    }
}

// MARK: - Horizon

/// One horizon direction (JS HorizonPoint = DemHorizonPoint | ObservedHorizonPoint, plus the server's extras).
///  - DEM point: distanceKm + heightM (terrain above sea level), optional alternates ([distanceKm, heightM] of
///    other points that would be highest in other air), floorM (lowest surface the line of sight crosses),
///    baseCandidates ([distanceKm, heightM] of the mountain-free surface's points, for the base level).
///  - measured point: elevationDeg (apparent angle, refraction included); distanceKm / heightM absent.
/// JS tells them apart with `'heightM' in p` / `distanceKm === undefined`; here `isDem`.
public struct HorizonPoint: Codable, Sendable, Hashable {
    public var azimuthDeg: Double
    public var distanceKm: Double?
    public var heightM: Double?
    public var alternates: [[Double]]?
    public var floorM: Double?
    public var baseCandidates: [[Double]]?
    public var elevationDeg: Double?

    public init(azimuthDeg: Double, distanceKm: Double? = nil, heightM: Double? = nil, alternates: [[Double]]? = nil,
                floorM: Double? = nil, baseCandidates: [[Double]]? = nil, elevationDeg: Double? = nil) {
        self.azimuthDeg = azimuthDeg; self.distanceKm = distanceKm; self.heightM = heightM
        self.alternates = alternates; self.floorM = floorM; self.baseCandidates = baseCandidates
        self.elevationDeg = elevationDeg
    }

    public static func dem(azimuthDeg: Double, distanceKm: Double, heightM: Double, alternates: [[Double]]? = nil,
                           floorM: Double? = nil, baseCandidates: [[Double]]? = nil) -> HorizonPoint {
        HorizonPoint(azimuthDeg: azimuthDeg, distanceKm: distanceKm, heightM: heightM, alternates: alternates,
                     floorM: floorM, baseCandidates: baseCandidates)
    }

    public static func observed(azimuthDeg: Double, elevationDeg: Double) -> HorizonPoint {
        HorizonPoint(azimuthDeg: azimuthDeg, elevationDeg: elevationDeg)
    }

    /// A DEM point (JS `'heightM' in p`).
    public var isDem: Bool { heightM != nil }
}

/// One observer of a horizon set (JS HorizonSetPoint): lat / lon, ground (m), height (eye, m above sea level,
/// may be negative), the sunrise / sunset horizons, and wins (azimuth ranges where this vantage point wins).
/// groundM / base: the server's extra fields (base = its terrain_base.py diagnostics), kept as-is.
public struct HorizonSetPoint: Codable, Sendable, Hashable {
    public var lat: Double
    public var lon: Double
    public var ground: Double
    public var height: Double
    public var groundM: Double?
    public var sunrise: HorizonProfile?
    public var sunset: HorizonProfile?
    public var wins: [String: [[Double]]]?
    public var base: JSONValue?
    /// With a part of the horizon (`HorizonSet.window`): by event, the whole horizon's lowest floor (nil: none has one) and its lowest
    /// terrain, m, so that a ray may go as low as with the whole.
    public var lowest: [String: [Double?]]?

    public init(lat: Double, lon: Double, ground: Double, height: Double, groundM: Double? = nil,
                sunrise: [HorizonPoint]? = nil, sunset: [HorizonPoint]? = nil,
                wins: [String: [[Double]]]? = nil, base: JSONValue? = nil, lowest: [String: [Double?]]? = nil) {
        self.lat = lat; self.lon = lon; self.ground = ground; self.height = height; self.groundM = groundM
        self.sunrise = sunrise.map { HorizonProfile($0) }; self.sunset = sunset.map { HorizonProfile($0) }
        self.wins = wins; self.base = base; self.lowest = lowest
    }

    /// The horizon for an event (JS `p[event]`).
    public func horizon(_ event: SolarEvent) -> HorizonProfile? { event == .sunrise ? sunrise : sunset }
}

/// The server's area for an area=auto horizon (horizon-client.js AreaInfo). bbox = [south, west, north, east].
public struct AreaInfo: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var kind: String?
    public var level: Double?
    public var source: String?
    public var places: [String]?
    public var bbox: [Double]
    public var radiusKm: Double?
    public var polygons: [[[Double]]]?

    public init(id: String, name: String, kind: String? = nil, level: Double? = nil, source: String? = nil, places: [String]? = nil,
                bbox: [Double], radiusKm: Double? = nil, polygons: [[[Double]]]? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.level = level; self.source = source; self.places = places
        self.bbox = bbox; self.radiusKm = radiusKm; self.polygons = polygons
    }
}

/// One direction of the composite moon horizon (horizon-client.js MoonHorizonEntry).
public struct MoonHorizonEntry: Codable, Sendable, Hashable {
    public var azimuthDeg: Double
    public var distanceKm: Double
    public var heightM: Double
    public var observerM: Double
    public var tiltDeg: Double

    public init(azimuthDeg: Double, distanceKm: Double, heightM: Double, observerM: Double, tiltDeg: Double) {
        self.azimuthDeg = azimuthDeg; self.distanceKm = distanceKm; self.heightM = heightM; self.observerM = observerM; self.tiltDeg = tiltDeg
    }
}

/// The composite moonrise / moonset horizon (horizon-client.js MoonHorizon).
public struct MoonHorizon: Codable, Sendable, Hashable {
    public var lat: Double
    public var lon: Double
    public var percentile: Double?
    public var spots: Double?
    public var spotsUsed: Double?
    public var moonrise: [MoonHorizonEntry]?
    public var moonset: [MoonHorizonEntry]?

    public init(lat: Double, lon: Double, percentile: Double? = nil, spots: Double? = nil, spotsUsed: Double? = nil,
                moonrise: [MoonHorizonEntry]? = nil, moonset: [MoonHorizonEntry]? = nil) {
        self.lat = lat; self.lon = lon; self.percentile = percentile; self.spots = spots; self.spotsUsed = spotsUsed
        self.moonrise = moonrise; self.moonset = moonset
    }
}

/// The dates (ISO, inclusive) a part of a horizon was made for.
public struct HorizonWindow: Codable, Sendable, Hashable {
    public var from: String
    public var to: String
    public init(from: String, to: String) { self.from = from; self.to = to }
}

/// What the server's /v1/horizon returns (JS HorizonSet / refraction-snapshot.js Horizon): mode 'point' (the
/// exact place) or 'vantage' (vantage points within a radius / area, each with its own horizon). Fields the
/// calculator does not read (params, terrain, ...) are kept as raw JSON so a stored copy round-trips.
public struct HorizonSet: Codable, Sendable, Hashable {
    public var mode: String
    public var points: [HorizonSetPoint]
    public var params: JSONValue?
    public var terrain: JSONValue?
    public var candidates: Double?
    public var gridM: Double?
    public var seaTiles: JSONValue?
    public var area: AreaInfo?
    public var areaNote: String?
    public var moon: MoonHorizon?
    /// Every vantage point carries its whole horizon, not only the directions it usually wins in: any of them can be the day's
    /// first (last) to see the Sun.
    public var fullHorizons: Bool?
    /// The server's name for the whole horizon: a part of it (`window`) and the whole have the same.
    public var id: String?
    /// Whether the place has a base level: its candidates are in the profiles, or were left out (`baseLeftOut`).
    public var hasBase: Bool?
    public var baseLeftOut: Bool?
    /// Only the directions the Sun passes on these dates; nil: the whole horizon.
    public var window: HorizonWindow?
    /// Each point has a profile only for the event it is kept for; the other is empty.
    public var needed: Bool?
    /// From before a change of the server's method, which it is computing this place again for.
    public var outdated: Bool?

    public init(mode: String, points: [HorizonSetPoint], params: JSONValue? = nil, terrain: JSONValue? = nil,
                candidates: Double? = nil, gridM: Double? = nil, seaTiles: JSONValue? = nil,
                area: AreaInfo? = nil, areaNote: String? = nil, moon: MoonHorizon? = nil, fullHorizons: Bool? = nil) {
        self.mode = mode; self.points = points; self.params = params; self.terrain = terrain
        self.candidates = candidates; self.gridM = gridM; self.seaTiles = seaTiles
        self.area = area; self.areaNote = areaNote; self.moon = moon; self.fullHorizons = fullHorizons
    }

    public var isVantage: Bool { mode == "vantage" }

    /// The server's first algorithm (terrain.algo) whose spots can be split by event: a spot kept for sunset alone could see the Sun
    /// rise first before it.
    private static let splitAlgo = 8.0

    /// The points a visible sunrise or sunset is looked for from: those with a profile for it, and where the server says which it keeps
    /// for that event (their `wins`), only these.
    public func eventSpots(_ event: SolarEvent) -> [HorizonSetPoint] {
        let points = points.filter { !($0.horizon(event) ?? []).isEmpty }
        guard fullHorizons == true, (terrain?["algo"]?.number ?? 1) >= Self.splitAlgo else { return points }
        let needed = points.filter { !($0.wins?[event.rawValue] ?? []).isEmpty }
        return needed.isEmpty ? points : needed
    }

    /// Whether the place has a base level: the server says so, or its candidates are here.
    public var carriesBase: Bool {
        hasBase ?? points.contains { $0.sunrise?.carriesBase ?? false || $0.sunset?.carriesBase ?? false }
    }

    /// Whether the set has the directions of a date (a part has only its days').
    public func covers(_ date: PlainDate) -> Bool {
        guard let w = window else { return true }
        let d = date.description
        return d >= w.from && d <= w.to
    }
}

/// Options for the visible sunrise / sunset (JS VisibleOptions). limb: 'any' (default) | 'top' | 'bottom' | 'full'.
/// observerHeightM: the eye's height above sea level when it differs from the GeoLocation's (below sea level).
/// eyeAboveGroundM: the eye's height above its ground for a plain profile's forecast sunrise (SunriseRule); left out, on the ground.
/// averageIfHeld (default true): a sunrise in a forecast's air by the three-second rule, or in average air where that air gives none.
/// False: the one time the air gives as it is.
public struct VisibleOptions: Codable, Sendable, Hashable {
    public var stepSeconds: Double?
    public var maxGapDeg: Double?
    public var inversionCorrection: Bool?
    public var limb: String?
    public var observerHeightM: Double?
    public var eyeAboveGroundM: Double?
    public var averageIfHeld: Bool?

    public init(stepSeconds: Double? = nil, maxGapDeg: Double? = nil,
                inversionCorrection: Bool? = nil, limb: String? = nil, observerHeightM: Double? = nil,
                eyeAboveGroundM: Double? = nil, averageIfHeld: Bool? = nil) {
        self.stepSeconds = stepSeconds; self.maxGapDeg = maxGapDeg
        self.inversionCorrection = inversionCorrection; self.limb = limb; self.observerHeightM = observerHeightM
        self.eyeAboveGroundM = eyeAboveGroundM; self.averageIfHeld = averageIfHeld
    }
}

// MARK: - Haze and light pollution

/// Hourly aerosol optical depth (550 nm) at lat / lon: aod[i] at unix second t0 + i * step (star-nightfall.js HazeSeries).
public struct HazeSeries: Codable, Sendable, Hashable {
    public var lat: Double
    public var lon: Double
    public var t0: Double
    public var step: Double
    public var aod: [Double?]

    public init(lat: Double, lon: Double, t0: Double, step: Double, aod: [Double?]) {
        self.lat = lat; self.lon = lon; self.t0 = t0; self.step = step; self.aod = aod
    }
}

/// Evening haze and light pollution for a place (star-nightfall.js HazeData; open-meteo-haze.js fills it).
/// normals: CAMS archive (Aug 2022 on), forecast: CAMS (or GEFS-Aerosols, forecastSource 'gefs') or nil;
/// blpCdM2: light pollution, cd/m^2 (the refraction server's), nil if unknown; aodScale: the server's AERONET
/// calibration of CAMS (multiplies CAMS values, not a GEFS forecast); normalsRange: [from, to] ISO dates.
public struct HazeData: Codable, Sendable, Hashable {
    public var normals: HazeSeries
    public var forecast: HazeSeries?
    public var blpCdM2: Double?
    public var forecastFetchedAt: Double?
    public var normalsRange: [String]
    public var source: String
    public var forecastSource: String?
    public var aodScale: Double?

    public init(normals: HazeSeries, forecast: HazeSeries? = nil, blpCdM2: Double? = nil, forecastFetchedAt: Double? = nil,
                normalsRange: [String], source: String, forecastSource: String? = nil, aodScale: Double? = nil) {
        self.normals = normals; self.forecast = forecast; self.blpCdM2 = blpCdM2
        self.forecastFetchedAt = forecastFetchedAt; self.normalsRange = normalsRange; self.source = source
        self.forecastSource = forecastSource; self.aodScale = aodScale
    }
}

/// 'medium' | 'small' (star-nightfall.js StarClass).
public enum StarClass: String, Codable, Sendable, Hashable {
    case medium, small
}

/// When the haze is read (star-nightfall.js HazeMoment): the Sun's centre depressionDeg below the horizon
/// (unrefracted), before sunrise (rising) or after sunset.
public struct HazeMoment: Codable, Sendable, Hashable {
    public var depressionDeg: Double
    public var rising: Bool
    public init(depressionDeg: Double, rising: Bool) { self.depressionDeg = depressionDeg; self.rising = rising }
}

// MARK: - Raw JSON

/// Any JSON value, for server fields kept but not interpreted.
public enum JSONValue: Codable, Sendable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}
