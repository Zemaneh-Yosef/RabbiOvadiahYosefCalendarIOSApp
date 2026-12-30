// ROYZmanimCalendar.swift — a KosherSwift ComprehensiveZmanimCalendar with the weather, terrain and haze data, as the
// Android app's ROZmanimCalendar: the calculator is the weather-aware ROYSPACalculator, so every KosherSwift getter uses the
// day's air; the visible sunrise, the haze delay and the base level are added here.
//
// The base level (website core/ROYZmanim.js baseLevelDay): with the refraction server's base candidates, the elevated
// sunrise and sunset are measured from the land the horizon lies on, not from the sea.
//  - The listed pair (getSunrise / getSunset, getListedSunrise / getListedSunset): each over its own base. Sunset, candle
//    lighting and the fixed-minute times after sunset count from the listed sunset.
//  - The hours' pair (getSunriseBasedOnElevationSetting / getSunsetBasedOnElevationSetting): one base at both ends, the one
//    giving the longer day, so the seasonal hours are equal and the day is centred on chatzot. Every seasonal zman counts
//    from it.
// Without base candidates both pairs are KosherSwift's (by the elevation setting).
//
// Not thread-safe (like KosherSwift's calendars); the context it is built from is, and may be shared.

import Foundation
import KosherSwift

/// The day's base levels: heights in metres, and which event's base the seasonal hours use.
public struct ROYBaseLevelDay: Hashable, Sendable {
    public let sunriseBaseM: Double
    public let sunsetBaseM: Double
    /// The seasonal hours are counted at this event's base (the longer of the two days), at both ends.
    public let hoursFrom: SolarEvent
}

/// The times of a day that depend on the weather, terrain and haze data, computed on the phone and sent to the watch (which
/// has none of those data). The watch's calendar uses them in place of its own; every other zman follows from them.
public struct ROYSyncedDay: Codable, Hashable, Sendable {
    public var seaLevelSunrise, seaLevelSunset: Date?
    /// The elevated sunrise and sunset (getSunrise / getSunset).
    public var sunrise, sunset: Date?
    /// The sunrise and sunset to show (getListedSunrise / getListedSunset).
    public var listedSunrise, listedSunset: Date?
    /// The sunrise and sunset the seasonal hours count from (the elevation setting's, or the base level's hours pair).
    public var hoursSunrise, hoursSunset: Date?
    /// The visible sunrise over the terrain; nil when there is none.
    public var haNetz: Date?
    /// The visible sunrise is traced through the day's weather (shown to the second).
    public var haNetzWeatherBased: Bool
    /// The 7.165 degree Tzeit, moved by the evening's haze.
    public var tzeit7165WithHaze: Date?

    public init(seaLevelSunrise: Date?, seaLevelSunset: Date?, sunrise: Date?, sunset: Date?, listedSunrise: Date?,
                listedSunset: Date?, hoursSunrise: Date?, hoursSunset: Date?, haNetz: Date?, haNetzWeatherBased: Bool,
                tzeit7165WithHaze: Date?) {
        self.seaLevelSunrise = seaLevelSunrise; self.seaLevelSunset = seaLevelSunset
        self.sunrise = sunrise; self.sunset = sunset
        self.listedSunrise = listedSunrise; self.listedSunset = listedSunset
        self.hoursSunrise = hoursSunrise; self.hoursSunset = hoursSunset
        self.haNetz = haNetz; self.haNetzWeatherBased = haNetzWeatherBased; self.tzeit7165WithHaze = tzeit7165WithHaze
    }
}

open class ROYZmanimCalendar: ComprehensiveZmanimCalendar {
    /// The data and settings (shared caches). Replace it when the settings or the data change.
    public private(set) var context: ROYZmanimContext
    /// The phone's times for the current place, by date (the watch); nil = compute them here.
    public var syncedDays: ((LocalDate) -> ROYSyncedDay?)?
    /// The phone's reference days of the degree-based times (`syncedEquinox()`), by date; nil = that day's in `syncedDays`.
    public var syncedEquinoxes: ((LocalDate) -> ROYSyncedDay?)?

    /// The day's sunrise and sunset pairs, recomputed when the date or the place changes.
    private struct Day {
        var listedSunrise: Date?, listedSunset: Date?
        var hoursSunrise: Date?, hoursSunset: Date?
        var base: ROYBaseLevelDay?
    }
    private var day: Day?
    private var dayKey: String?

    // MARK: Construction

    public init(geoLocation: GeoLocation, context: ROYZmanimContext, localDate: LocalDate? = nil) {
        self.context = context
        super.init(geoLocation: geoLocation)
        if let d = localDate { self.localDate = d }
        configure()
    }

    /// For KosherSwift's copy(): a calendar on standard air until copyState gives it this one's context.
    public required init(geoLocation: GeoLocation) {
        context = .standard(ROYZmanimSettings(inIsrael: false))
        super.init(geoLocation: geoLocation)
        configure()
    }

    private func configure() {
        astronomicalCalculator = context.calculator(for: geoLocation)
        useElevation = context.resolvedUseElevation
        day = nil; dayKey = nil
    }

    /// Use other data or settings (the date and place stay).
    open func setContext(_ context: ROYZmanimContext) {
        self.context = context
        configure()
    }

    override open func setGeoLocation(geoLocation: GeoLocation) {
        super.setGeoLocation(geoLocation: geoLocation)
        configure()
    }

    /// A copy with this calendar's data and synced times. (Overriding `copyState` instead doesn't work from outside
    /// KosherSwift: its base declaration isn't open there, so `copy()` never calls an override made here.)
    override open func copy() -> Self {
        let c = super.copy()
        c.context = context
        c.syncedDays = syncedDays
        c.syncedEquinoxes = syncedEquinoxes
        c.configure()
        return c
    }

    // MARK: State for the app

    /// The elevation setting in effect (see ``ROYZmanimContext/resolvedUseElevation``).
    public var resolvedUseElevation: Bool { context.resolvedUseElevation }
    /// The place has a base level (the horizon set carries base candidates).
    public var baseLevelAvailable: Bool { context.baseLevelAvailable }
    /// The base level the current date's times use; nil = none (no base level, elevation off, or none for the day's directions).
    public var baseLevelDayInfo: ROYBaseLevelDay? { current().base }

    private var synced: ROYSyncedDay? { syncedDays?(localDate) }

    // MARK: Sunrise and sunset

    /// The elevated sunrise: over its own base level when the day has one, else KosherSwift's.
    override open func getSunrise() -> Date? {
        if let s = synced { return s.sunrise }
        let d = current()
        return d.base != nil ? d.listedSunrise : super.getSunrise()
    }

    /// The elevated sunset: over its own base level when the day has one, else KosherSwift's.
    override open func getSunset() -> Date? {
        if let s = synced { return s.sunset }
        let d = current()
        return d.base != nil ? d.listedSunset : super.getSunset()
    }

    override open func getSeaLevelSunrise() -> Date? {
        if let s = synced { return s.seaLevelSunrise }
        return super.getSeaLevelSunrise()
    }

    override open func getSeaLevelSunset() -> Date? {
        if let s = synced { return s.seaLevelSunset }
        return super.getSeaLevelSunset()
    }

    /// The sunrise the seasonal hours start from: the base level's hours pair, else by the elevation setting.
    override open func getSunriseBasedOnElevationSetting() -> Date? {
        if let s = synced { return s.hoursSunrise }
        let d = current()
        return d.base != nil ? d.hoursSunrise : super.getSunriseBasedOnElevationSetting()
    }

    /// The sunset the seasonal hours end at: the base level's hours pair, else by the elevation setting.
    override open func getSunsetBasedOnElevationSetting() -> Date? {
        if let s = synced { return s.hoursSunset }
        let d = current()
        return d.base != nil ? d.hoursSunset : super.getSunsetBasedOnElevationSetting()
    }

    /// The sunrise to show: over its base level when the day has one, else by the elevation setting.
    open func getListedSunrise() -> Date? {
        if let s = synced { return s.listedSunrise }
        let d = current()
        return d.base != nil ? d.listedSunrise : super.getSunriseBasedOnElevationSetting()
    }

    /// The sunset to show (and the one candle lighting and the fixed-minute times after sunset count from): over its base
    /// level when the day has one, else by the elevation setting.
    open func getListedSunset() -> Date? {
        if let s = synced { return s.listedSunset }
        let d = current()
        return d.base != nil ? d.listedSunset : super.getSunsetBasedOnElevationSetting()
    }

    /// Candle lighting: candleLightingOffset minutes before the listed sunset.
    override open func getCandleLighting() -> Date? {
        getListedSunset()?.addingTimeInterval(-getCandleLightingOffset() * 60)
    }

    /// ateretTorahSunsetOffset minutes after the listed sunset.
    override open func getTzaisAteretTorah() -> Date? {
        getTzaisAteretTorah(minutes: getAteretTorahSunsetOffset())
    }

    /// `minutes` fixed minutes after the listed sunset.
    override open func getTzaisAteretTorah(minutes: Double) -> Date? {
        guard let tzeit = getListedSunset()?.addingTimeInterval(minutes * 60) else { return nil }
        // never later than chatzot layla, which comes first only in the far north or south (from about 65 degrees)
        return getSolarMidnight().map { min($0, tzeit) } ?? tzeit
    }

    /// The day of `date`'s year that the Amudei Horaah zmanim are measured from (KosherSwift's equinox).
    public static func equinox(of date: LocalDate) -> LocalDate { LocalDate(year: date.year, month: 3, day: 17) }

    /// On a plain calendar in the place's monthly average air: that day's own weather doesn't move the rest of the year. With synced
    /// times, from those.
    override open func getEquinoxPercentOfShaahZmanis(degrees: Double, sunset: Bool) -> Double? {
        let equinox = Self.equinox(of: localDate)
        let calendar: ComprehensiveZmanimCalendar
        if let day = syncedEquinoxes?(equinox) ?? syncedDays?(equinox) {
            let c = copy()
            c.syncedDays = { _ in day }
            calendar = c
        } else {
            calendar = equinoxCalendar()
        }
        calendar.localDate = equinox
        let percentage = calendar.getPercentOfShaahZmanisFromDegrees(degrees: degrees, sunset: sunset)
        return percentage == Double.leastNonzeroMagnitude ? nil : percentage
    }

    private func equinoxCalendar() -> ComprehensiveZmanimCalendar {
        let calendar = ComprehensiveZmanimCalendar(geoLocation: geoLocation.copy())
        calendar.astronomicalCalculator = context.equinoxCalculator(for: geoLocation)
        return calendar
    }

    /// The reference day of the current date's degree-based times (`equinox(of:)`), for the watch and the widgets: its sea-level
    /// times in the place's monthly average air, the only ones they are measured from.
    public func syncedEquinox() -> ROYSyncedDay {
        let calendar = equinoxCalendar()
        calendar.localDate = Self.equinox(of: localDate)
        return ROYSyncedDay(seaLevelSunrise: calendar.getSeaLevelSunrise(), seaLevelSunset: calendar.getSeaLevelSunset(), sunrise: nil, sunset: nil,
                            listedSunrise: nil, listedSunset: nil, hoursSunrise: nil, hoursSunset: nil, haNetz: nil, haNetzWeatherBased: false,
                            tzeit7165WithHaze: nil)
    }

    // MARK: Visible sunrise

    /// The place and date of the visible sunrise (ending with the date, for the store's pruning).
    /// The netz's options: the first glimpse, with Keller & Hall's dawn-inversion correction (on by default, as on the
    /// website's getNetz since 2 December 2026).
    static let firstGlimpse = VisibleOptions(inversionCorrection: true)

    /// Without the elevation: it is traced from the horizon's own vantage points at their own heights, so the place's (which the
    /// elevation setting changes) has no part in it.
    private var visibleKey: String {
        "\(geoLocation.getLatitude())|\(geoLocation.getLongitude())|\(geoLocation.getTimeZone().identifier)|\(PlainDate(localDate).description)"
    }
    private var visiblePlace: GeoLocation {
        GeoLocation(locationName: geoLocation.getLocationName(), latitude: geoLocation.getLatitude(), longitude: geoLocation.getLongitude(),
                    elevation: 0, timeZone: geoLocation.getTimeZone())
    }

    /// The visible sunrise over the terrain horizon; nil without terrain data or when the Sun isn't seen to rise. Ray
    /// traced once per date and place, then kept in the context. Where tracing is put off the main thread, the time stored from older
    /// data meanwhile (nil without one); `hasVisibleSunrise` tells whether it is final.
    open func getHaNetz() -> Date? {
        if let s = synced { return s.haNetz }
        // (of a horizon still loading, only the forecast's days are here)
        guard let horizon = context.horizon, horizon.covers(PlainDate(localDate)) else { return nil }
        let date = localDate, geo = geoLocation, tracer = self.tracer
        if context.defersTraces && !context.hasVisibleSunrise(visibleKey) {
            let calendar = ROYZmanimCalendar(geoLocation: geo, context: context, localDate: date)
            context.traceInBackground(visibleKey) { _ = calendar.getHaNetz() }
            // from the forecast or terrain before these, until it is done (as Android): not the sea-level sunrise in between
            return VisibleSunriseStore.shared?.getOlder(visibleKey).map { Date(timeIntervalSince1970: $0.rounded() / 1000) }
        }
        let place = visiblePlace
        let ms = context.visibleSunrise(visibleKey) {
            // (a new day since the horizon was read)
            let today = ((DataEnvironment.systemClock() + place.getLongitude() / 15 * 3_600_000) / 86_400_000).rounded(.down)
            horizon.holdWeek(from: PlainDate(epochDay: Int(today) - 1), latitude: place.getLatitude())
            return try tracer.visibleSunrise(date, place, horizon, Self.firstGlimpse)
        }
        return ms.isFinite ? Date(timeIntervalSince1970: ms.rounded() / 1000) : nil
    }

    /// The sunrise shown when there is no visible sunrise: the later of the sea-level and the listed sunrise.
    open func getHaNetzFallback() -> Date? {
        Self.later(getSeaLevelSunrise(), getListedSunrise())
    }

    /// The moment the whole disk of the Sun is seen above the terrain (Halacha Berura); without a terrain horizon, the
    /// visible (or fallback) sunrise moved by the time the Sun takes to rise by its own diameter at sea level.
    open func getSunriseFullDisk() -> Date? {
        if synced == nil, let horizon = context.horizon, horizon.covers(PlainDate(localDate)) {
            let options = VisibleOptions(stepSeconds: 10, inversionCorrection: false, limb: "full")
            let date = localDate, geo = visiblePlace, tracer = self.tracer
            let ms = context.visibleSunrise("full|\(visibleKey)") { try tracer.visibleSunrise(date, geo, horizon, options) }
            if ms.isFinite { return Date(timeIntervalSince1970: ms.rounded() / 1000) }
        }
        let zenith = AstronomicalCalendar.GEOMETRIC_ZENITH - calc.getSolarRadius() + calc.getRefraction()
        guard let netz = getHaNetz() ?? getHaNetzFallback(), let seaLevel = super.getSeaLevelSunrise(),
              let diameter = getSunriseOffsetByDegrees(offsetZenith: zenith) else { return nil }
        return netz.addingTimeInterval(diameter.timeIntervalSince(seaLevel))
    }

    /// Chatzot: when the Sun is highest. It needs no sunrise or sunset, so it is known without the weather and never moves when that
    /// loads. Chatzot layla (`getSolarMidnight()`) is likewise when the Sun is lowest, the night after this date's day.
    open func getChatzot() -> Date? { getSunTransit() }

    /// Whether the visible sunrise is traced through the day's weather (then it is shown to the second).
    public var isHaNetzWeatherBased: Bool {
        if let s = synced { return s.haNetzWeatherBased }
        return context.atmosphereProvider != nil
    }

    /// Whether the current date's visible sunrise is already computed (getHaNetz is then cheap).
    public var hasVisibleSunrise: Bool {
        synced != nil || !(context.horizon?.covers(PlainDate(localDate)) ?? false) || context.hasVisibleSunrise(visibleKey)
    }

    // MARK: Haze

    /// How much later (negative: earlier) nightfall by the stars comes at the evening's haze than at the place's average, at
    /// `degree` below the horizon; nil without haze data.
    open func getHazeDelay(degree: Double) -> TimeInterval? {
        guard let haze = context.haze else { return nil }
        let geo = geoLocation, date = PlainDate(localDate), cap = context.settings.hazeMaxDelayMinutes
        let entry = context.hazeDelay("\(placeKey)|\(date)|\(degree)") {
            StarNightfall.hazeDelayEntry(haze, date, latitude: geo.getLatitude(), longitude: geo.getLongitude(),
                                         elevationM: geo.getElevation(), degree: degree, maxDelayMinutes: cap)
        }
        return entry.ms.rounded() / 1000
    }

    /// Tzeit when the Sun is `degree` below the horizon, moved by the haze delay, never past solar midnight. Where the Sun doesn't get that low before
    /// solar midnight: 5.2 degrees (from a higher degree), else solar midnight.
    open func getDegreeTzetWithHaze(degree: Double) -> Date? {
        if degree == 7.165, let s = synced { return s.tzeit7165WithHaze }
        let tzeit = getSunsetOffsetByDegrees(offsetZenith: AstronomicalCalendar.GEOMETRIC_ZENITH + degree)
        let midnight = getSolarMidnight()
        if tzeit == nil || (midnight != nil && tzeit! > midnight!) {
            return degree > 5.2 ? getDegreeTzetWithHaze(degree: 5.2) : midnight
        }
        guard let tzeit, let delay = getHazeDelay(degree: degree) else { return tzeit }
        let moved = tzeit.addingTimeInterval(delay)
        return midnight.map { min(moved, $0) } ?? moved
    }

    /// The times the watch needs for the current date (see ``ROYSyncedDay``). onlyKnownNetz: the visible sunrise only if it is already
    /// computed (yesterday's, which has passed).
    public func syncedDay(onlyKnownNetz: Bool = false) -> ROYSyncedDay {
        ROYSyncedDay(seaLevelSunrise: getSeaLevelSunrise(), seaLevelSunset: getSeaLevelSunset(), sunrise: getSunrise(),
                     sunset: getSunset(), listedSunrise: getListedSunrise(), listedSunset: getListedSunset(),
                     hoursSunrise: getSunriseBasedOnElevationSetting(),
                     hoursSunset: getSunsetBasedOnElevationSetting(), haNetz: !onlyKnownNetz || hasVisibleSunrise ? getHaNetz() : nil,
                     haNetzWeatherBased: isHaNetzWeatherBased, tzeit7165WithHaze: getDegreeTzetWithHaze(degree: 7.165))
    }

    // MARK: The day's pairs

    private var calc: ROYSPACalculator { context.calculator(for: geoLocation) }
    /// For the long ray tracing, so it doesn't hold `calc`'s lock (see ``ROYZmanimContext/tracer(for:)``).
    private var tracer: ROYSPACalculator { context.tracer(for: geoLocation) }
    private var placeKey: String {
        "\(geoLocation.getLatitude())|\(geoLocation.getLongitude())|\(geoLocation.getElevation())|\(geoLocation.getTimeZone().identifier)"
    }

    private func current() -> Day {
        // the context decides the elevation, whatever the app sets on the property
        if useElevation != context.resolvedUseElevation { useElevation = context.resolvedUseElevation }
        let key = "\(PlainDate(localDate).description)|\(placeKey)|\(context.ownBases?.version ?? 0)"
        if let d = day, dayKey == key { return d }
        if astronomicalCalculator !== calc { astronomicalCalculator = calc }
        if context.defersTraces && !hasBaseLevels {
            let calendar = ROYZmanimCalendar(geoLocation: geoLocation, context: context, localDate: localDate)
            context.traceInBackground("base|\(key)") { _ = calendar.getSunriseBasedOnElevationSetting() }
            return Day()
        }
        var d = Day()
        if let b = baseLevelDay() {
            (d.listedSunrise, d.listedSunset) = b.listed
            (d.hoursSunrise, d.hoursSunset) = b.hours
            d.base = b.base
        }
        day = d; dayKey = key
        return d
    }

    /// The listed pair over each event's own base, and the hours' pair at the lower Sun's angle at both ends. nil = no base
    /// level (elevation off, no horizon, or no candidates for the day's sunrise or sunset direction).
    private func baseLevelDay() -> (listed: (Date?, Date?), hours: (Date?, Date?), base: ROYBaseLevelDay)? {
        guard context.usesBaseLevel, let horizon = context.horizon else { return nil }
        let geo = geoLocation, calc = self.calc, date = localDate
        let own = self.own, standIn = own == nil ? self.standIn : nil
        func levelOf(_ ev: ROYZmanimKit.SolarEvent) -> SetBaseLevel? {
            context.baseLevel(baseLevelKey(ev, own ?? standIn)) {
                guard let t = ev == .sunrise ? super.getSeaLevelSunrise() : super.getSeaLevelSunset() else { return nil }
                return tracer.baseLevel(on: date, geoLocation: geo, horizon: horizon, event: ev, seaLevelEpochMs: t.timeIntervalSince1970 * 1000, own: own, standIn: standIn)
            }
        }
        let levels = (levelOf(.sunrise), levelOf(.sunset))
        guard let rise = levels.0, let set = levels.1 else { return nil }
        func at(_ ev: ROYZmanimKit.SolarEvent, _ eyeM: Double, _ baseM: Double) -> Date? {
            let zc = ZmanimCalendar(geoLocation: BaseLevelGeometry.geoLocation(like: geo, eyeM: eyeM, baseM: baseM))
            zc.astronomicalCalculator = calc
            zc.useElevation = true
            zc.localDate = date
            return ev == .sunrise ? zc.getSunrise() : zc.getSunset()
        }
        let listed = (at(.sunrise, rise.eyeM, rise.baseM), at(.sunset, set.eyeM, set.baseM))
        guard listed.0 != nil, listed.1 != nil else { return nil }
        let byRise = (listed.0, at(.sunset, rise.eyeM, rise.baseM))
        let bySet = (at(.sunrise, set.eyeM, set.baseM), listed.1)
        func length(_ d: (Date?, Date?)) -> Double {
            guard let a = d.0, let b = d.1 else { return -.infinity }
            return (b.timeIntervalSince1970 * 1000).rounded(.down) - (a.timeIntervalSince1970 * 1000).rounded(.down)
        }
        let fromSet = length(bySet) > length(byRise)
        return (listed, fromSet ? bySet : byRise,
                ROYBaseLevelDay(sunriseBaseM: rise.baseM, sunsetBaseM: set.baseM, hoursFrom: fromSet ? .sunset : .sunrise))
    }

    /// The candidates for this very place and elevation; nil while they aren't here (the nearest vantage point's are used).
    private var own: OwnBase? {
        guard let horizon = context.horizon else { return nil }
        return context.ownBases?.find(geoLocation.getLatitude(), geoLocation.getLongitude(), heightM: geoLocation.getElevation(), set: horizon)
    }

    /// Those of another height or a place nearby, until this one's are here.
    private var standIn: OwnBase? {
        guard let horizon = context.horizon else { return nil }
        return context.ownBases?.standIn(geoLocation.getLatitude(), geoLocation.getLongitude(), set: horizon)
    }

    private func baseLevelKey(_ ev: ROYZmanimKit.SolarEvent, _ own: OwnBase?) -> String {
        let geo = geoLocation
        return "\(PlainDate(localDate).description)|\(ev.rawValue)|\(geo.getLatitude())|\(geo.getLongitude())|\(geo.getElevation())|\(own.map { "\($0.lat),\($0.lon),\($0.askedHeightM),\($0.base ?? "")" } ?? "")"
    }

    private var hasBaseLevels: Bool {
        guard context.usesBaseLevel, context.horizon != nil else { return true }
        let own = self.own ?? self.standIn
        return context.hasBaseLevel(baseLevelKey(.sunrise, own)) && context.hasBaseLevel(baseLevelKey(.sunset, own))
    }

    private static func later(_ a: Date?, _ b: Date?) -> Date? {
        guard let a = a else { return b }
        guard let b = b else { return a }
        return b > a ? b : a
    }
}
