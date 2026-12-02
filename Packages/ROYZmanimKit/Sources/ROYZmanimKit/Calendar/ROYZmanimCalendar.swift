// ROYZmanimCalendar.swift — core/ROYZmanim.js (ZemanimMathBase + ZemanFunctions, website @1329b59) as a KosherSwift
// ComprehensiveZmanimCalendar, so the iOS app's existing getters give the website's times.
//
// Two ways in:
//  - the website's own getters, under the website's names (getAlotHashahar, getNetz, getTzetMelakha, ...), ported line
//    for line (integer-nanosecond seasonal arithmetic, the same fallbacks);
//  - KosherSwift's getters, which follow because the seams they are built on return the website's values:
//    getSunrise/SunsetBasedOnElevationSetting = the pair the seasonal hours are counted from (the base level's, or the
//    elevation setting's), the listed sunset for the fixed-minute times (candle lighting, Ateret Torah, 72 minutes), and
//    the astronomical chatzot. Where KosherSwift's formula differs from the website's, the getter is overridden (see each).
//
// Not thread-safe (like KosherSwift's calendars); the context it is built from is, and may be shared.

import Foundation
import KosherSwift

/// The visible sunrise (website getNetz): the sunrise seen over the terrain, or, without one, the fallback.
public struct ROYNetz: Hashable, Sendable {
    public let time: Date
    /// true: seen over the terrain (show seconds). false: the fallback (the later of the sea-level and the listed sunrise).
    public let isVisible: Bool
}

/// Tzet Melakha with what it was computed from (website getTzetMelakha's `{ time, minutes, degree, hazeDelay }`).
public struct ROYTzetMelakha: Hashable, Sendable {
    public let time: Date
    public let minutes: Double?
    public let degree: Double?
    /// The haze delay applied (ms), when the single-degree result carries one.
    public let hazeDelayMs: Double?
}

/// The day's base levels (website timeRange.current.base): heights in metres, and which event's base the hours use.
public struct ROYBaseLevelDay: Hashable, Sendable {
    public let sunriseBaseM: Double
    public let sunsetBaseM: Double
    /// The seasonal hours are counted at this event's base (the longer of the two days), at both ends.
    public let hoursFrom: SolarEvent
}

open class ROYZmanimCalendar: ComprehensiveZmanimCalendar {
    /// The data and settings (shared caches). Replace it when the settings or the data change.
    public private(set) var context: ROYZmanimContext

    /// The day's times (website timeRange.current), recomputed when the date or the place changes.
    struct Day {
        var listedSunrise: Date?, listedSunset: Date?
        var sunrise: Date?, sunset: Date?          // the hours' pair
        var base: ROYBaseLevelDay?
        var hatzoth: Date?
        var dawn: Date?, nightfall: Date?, tzethakokhavim: Date?
        var graNs: Double?, mgaNs: Double?
    }
    struct Equinox { var dawn, nightfall, stringentNightfall, tzetHakokhavim, milLength: Double }  // nanoseconds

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
        context = .standard(ROYZmanimSettings(inIsrael: false, fixedMil: true))
        super.init(geoLocation: geoLocation)
        configure()
    }

    private func configure() {
        astronomicalCalculator = context.calculator(for: geoLocation)
        useElevation = context.resolvedUseElevation
        useAstronomicalChatzos = true
        useAstronomicalChatzosForOtherZmanim = false
        candleLightingOffset = context.settings.candleLighting
        if let m = context.settings.melakha.first?.minutes { ateretTorahSunsetOffset = m }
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

    override open func copyState(to copy: AstronomicalCalendar) {
        super.copyState(to: copy)
        if let c = copy as? ROYZmanimCalendar {
            let (offset, ateret) = (candleLightingOffset, ateretTorahSunsetOffset)
            c.context = context
            c.configure()
            c.candleLightingOffset = offset
            c.ateretTorahSunsetOffset = ateret
        }
    }

    // MARK: The app-facing state

    /// The elevation setting in effect (the maintainers' rule; see ``ROYZmanimContext/resolvedUseElevation``).
    public var resolvedUseElevation: Bool { context.resolvedUseElevation }
    /// The place has a base level (the horizon set carries base candidates).
    public var baseLevelAvailable: Bool { context.baseLevelAvailable }
    /// The base level the current date's times use; nil = none (no base level, explicitly off, or none for the day's directions).
    public var baseLevelDayInfo: ROYBaseLevelDay? { current().base }

    // MARK: Day state (ZemanimMathBase.setDate)

    private var settings: ROYZmanimSettings { context.settings }
    private var calc: ROYSPACalculator { context.calculator(for: geoLocation) }

    private var placeKey: String { "\(geoLocation.getLatitude())|\(geoLocation.getLongitude())|\(geoLocation.getElevation())|\(geoLocation.getTimeZone().identifier)" }
    private var dateKey: String { PlainDate(localDate).description }

    private func current() -> Day {
        // the context decides the elevation (the maintainers' rule), whatever the app sets on the property
        if useElevation != context.resolvedUseElevation { useElevation = context.resolvedUseElevation }
        let key = "\(dateKey)|\(placeKey)"
        if let d = day, dayKey == key { return d }
        if astronomicalCalculator !== calc { astronomicalCalculator = calc }
        let d = computeDay()
        day = d; dayKey = key
        return d
    }

    /// durationOfEquinoxDegreeSeasonalHour: the seasonal-hour fraction the Sun takes to reach `degree` below the horizon at
    /// sea level on March 17 of this year, as nanoseconds of a 60-minute hour (truncated, as the website does).
    func equinoxHourNs(_ degree: Double, sunset: Bool) -> Double {
        let year = localDate.year
        let key = "\(placeKey)|\(year)|\(degree)|\(sunset)"
        return context.equinoxHour(key) {
            let cal = ZmanimCalendar(geoLocation: geoLocation)
            cal.astronomicalCalculator = astronomicalCalculator
            cal.useElevation = useElevation
            cal.localDate = LocalDate(year: year, month: 3, day: 17)
            let pct = cal.getPercentOfShaahZmanisFromDegrees(degrees: degree, sunset: sunset)
            return (pct * 3_600_000_000_000).rounded(.towardZero)
        }
    }

    var equinox: Equinox {
        if settings.fixedMil {
            return Equinox(dawn: 72 * 60e9, nightfall: 13.5 * 60e9, stringentNightfall: 20 * 60e9, tzetHakokhavim: 72 * 60e9, milLength: 18 * 60e9)
        }
        return Equinox(dawn: equinoxHourNs(16.04, sunset: false), nightfall: equinoxHourNs(3.7, sunset: true),
                       stringentNightfall: equinoxHourNs(5.075, sunset: true), tzetHakokhavim: equinoxHourNs(16.04, sunset: true),
                       milLength: equinoxHourNs(4.8, sunset: true))
    }

    private func computeDay() -> Day {
        var c = Day()
        if let b = baseLevelDay() {
            (c.listedSunrise, c.listedSunset) = b.listed
            (c.sunrise, c.sunset) = b.hours
            c.base = b.base
        } else {
            c.sunrise = useElevation ? super.getSunrise() : super.getSeaLevelSunrise()
            c.sunset = useElevation ? super.getSunset() : super.getSeaLevelSunset()
            c.listedSunrise = c.sunrise
            c.listedSunset = c.sunset
        }
        c.graNs = Self.ns(c.sunrise, c.sunset)
        c.hatzoth = super.getSunTransit()
        let eq = equinox
        let seasonalDawn = Self.shifted(c.sunrise, c.graNs.map { -Self.seasonalNs(eq.dawn, $0) })
        if settings.fixedMil {
            c.dawn = seasonalDawn
        } else if let off = super.getSunriseOffsetByDegrees(offsetZenith: 98.5) {
            c.dawn = Self.earlier(seasonalDawn, off)
        } else {
            c.dawn = super.getSolarMidnight().map { $0.addingTimeInterval(-24 * 3600) }
        }
        c.nightfall = Self.shifted(c.sunset, c.graNs.map { Self.seasonalNs(eq.nightfall, $0) })
        let seasonalTzet = Self.shifted(c.sunset, c.graNs.map { Self.seasonalNs(eq.tzetHakokhavim, $0) })
        if settings.fixedMil {
            c.tzethakokhavim = seasonalTzet
        } else if let off = super.getSunsetOffsetByDegrees(offsetZenith: 98.5) {
            c.tzethakokhavim = Self.later(seasonalTzet, off)
        } else {
            c.tzethakokhavim = super.getSolarMidnight()
        }
        c.mgaNs = Self.ns(c.dawn, c.tzethakokhavim)
        return c
    }

    /// ROYZmanim.baseLevelDay: the listed pair over each event's own base, and the hours' pair at the lower Sun's angle at
    /// both ends. nil = count as before (no horizon, no candidates for the day's directions, or the base level not used).
    private func baseLevelDay() -> (listed: (Date?, Date?), hours: (Date?, Date?), base: ROYBaseLevelDay)? {
        guard settings.elevationChoice != .userOff, let horizon = context.horizon else { return nil }
        let geo = geoLocation, calc = self.calc, date = localDate
        func levelOf(_ ev: ROYZmanimKit.SolarEvent) -> SetBaseLevel? {
            context.baseLevel("\(dateKey)|\(ev.rawValue)|\(geo.getLatitude())|\(geo.getLongitude())|\(geo.getElevation())") {
                guard let t = ev == .sunrise ? super.getSeaLevelSunrise() : super.getSeaLevelSunset() else { return nil }
                return calc.baseLevel(on: date, geoLocation: geo, horizon: horizon, event: ev, seaLevelEpochMs: Self.ms(t))
            }
        }
        guard let rise = levelOf(.sunrise), let set = levelOf(.sunset) else { return nil }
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
            return Self.ms(b).rounded(.down) - Self.ms(a).rounded(.down)
        }
        let fromSet = length(bySet) > length(byRise)
        return (listed, fromSet ? bySet : byRise,
                ROYBaseLevelDay(sunriseBaseM: rise.baseM, sunsetBaseM: set.baseM, hoursFrom: fromSet ? .sunset : .sunrise))
    }

    // MARK: Time arithmetic (ROYZmanim.js shiftedBy / seasonalNanoseconds / later / earlier)

    static func ms(_ d: Date) -> Double { d.timeIntervalSince1970 * 1000 }
    static func ns(_ a: Date?, _ b: Date?) -> Double? {
        guard let a = a, let b = b else { return nil }
        return ((b.timeIntervalSince1970 - a.timeIntervalSince1970) * 1e9).rounded()
    }
    static func shifted(_ d: Date?, _ ns: Double?) -> Date? {
        guard let d = d, let ns = ns else { return nil }
        return Date(timeIntervalSince1970: d.timeIntervalSince1970 + ns / 1e9)
    }
    /// fixedToSeasonal: `portionNs` of a 12-hour day, scaled to `fullDayNs`, truncated to whole nanoseconds.
    static func seasonalNs(_ portionNs: Double, _ fullDayNs: Double) -> Double {
        (fullDayNs * (portionNs / 43_200_000_000_000)).rounded(.towardZero)
    }
    static func later(_ a: Date?, _ b: Date?) -> Date? {
        guard let a = a else { return b }
        guard let b = b else { return a }
        return b > a ? b : a
    }
    static func earlier(_ a: Date?, _ b: Date?) -> Date? {
        guard let a = a else { return b }
        guard let b = b else { return a }
        return b < a ? b : a
    }
    static let hourNs = 3_600_000_000_000.0, minuteNs = 60_000_000_000.0

    func seasonalAfter(_ start: Date?, _ portionNs: Double, fullDayNs: Double? = nil) -> Date? {
        guard let full = fullDayNs ?? current().graNs else { return nil }
        return Self.shifted(start, Self.seasonalNs(portionNs, full))
    }
    func seasonalBefore(_ end: Date?, _ portionNs: Double, fullDayNs: Double? = nil) -> Date? {
        guard let full = fullDayNs ?? current().graNs else { return nil }
        return Self.shifted(end, -Self.seasonalNs(portionNs, full))
    }

    // MARK: Visible sunrise and haze (ZemanimMathBase)

    private var visibleKey: String { "\(dateKey)|\(placeKey)" }

    /// The visible sunrise over the terrain on the current date, epoch ms (NaN without a horizon or when the Sun isn't
    /// seen to rise). Ray traced once per date and place, then cached in the context.
    open func getVisibleSunriseEpochMs() -> Double {
        guard let horizon = context.horizon else { return .nan }
        let date = localDate, geo = geoLocation, calc = self.calc, options = settings.visibleOptions ?? VisibleOptions()
        return context.visibleSunrise(visibleKey) { calc.getVisibleSunrise(date, geo, horizon, options) }
    }

    /// Whether the current date's visible sunrise is already computed (getNetz is then cheap).
    public var hasVisibleSunrise: Bool { context.horizon == nil || context.hasVisibleSunrise(visibleKey) }

    /// How much later (negative: earlier) nightfall by the stars comes at the evening's haze than at the place's average
    /// (website getHazeDelay), read at `degree` (default: the Tzet Melakha degree). nil when off or without data.
    open func getHazeDelayMs(degree: Double? = nil) -> Double? {
        hazeDelayEntry(degree ?? settings.hazeDegree).map { JS.round($0.ms) }
    }

    /// Whether getHazeDelayMs is the star model's own difference or a bound (website getHazeDelayStatus).
    open func getHazeDelayStatus(degree: Double? = nil) -> StarNightfall.HazeDelayStatus? {
        hazeDelayEntry(degree ?? settings.hazeDegree)?.status
    }

    private func hazeDelayEntry(_ degree: Double) -> StarNightfall.HazeDelay? {
        guard let haze = context.haze, settings.hazeTzet else { return nil }
        let geo = geoLocation, date = PlainDate(localDate), cap = settings.hazeMaxDelayMinutes
        return context.hazeDelay("\(visibleKey)|\(degree)") {
            StarNightfall.hazeDelayEntry(haze, date, latitude: geo.getLatitude(), longitude: geo.getLongitude(),
                                         elevationM: geo.getElevation(), degree: degree, maxDelayMinutes: cap)
        }
    }

    private func withHazeDelay(_ time: Date?, _ degree: Double) -> Date? {
        guard let t = time, let d = getHazeDelayMs(degree: degree) else { return time }
        return t.addingTimeInterval(d / 1000)
    }

    // MARK: The website's getters (ZemanFunctions)

    /// Dawn, `minutes` seasonal (Ohr HaChaim) or the equinox `degree` (Amudeh Hora'ah) before sunrise (website customDawn).
    open func customDawn(minutes: Double = 90, degree: Double = 19.8) -> Date? {
        let c = current()
        return settings.fixedMil ? seasonalBefore(c.sunrise, minutes * Self.minuteNs) : seasonalBefore(c.sunrise, equinoxHourNs(degree, sunset: false))
    }

    open func getAlotHashahar() -> Date? { current().dawn }

    open func getMisheyakir(_ percentage: Double = 5.0 / 6.0) -> Date? {
        let c = current()
        guard let full = Self.ns(c.dawn, c.sunrise) else { return nil }
        return Self.shifted(c.sunrise, -(full * percentage).rounded(.towardZero))
    }

    open func getEarlyMisheyakir() -> Date? { getMisheyakir(5.5 / 6) }

    /// Netz: the visible sunrise over the terrain; without one, the later of the sea-level and the listed sunrise.
    open func getNetz() -> ROYNetz? {
        let ms = getVisibleSunriseEpochMs()
        if ms.isFinite { return ROYNetz(time: Date(timeIntervalSince1970: JS.round(ms) / 1000), isVisible: true) }
        guard let t = Self.later(super.getSeaLevelSunrise(), current().listedSunrise) else { return nil }
        return ROYNetz(time: t, isVisible: false)
    }

    open func getSofZemanShemaMGA() -> Date? { let c = current(); return seasonalAfter(c.dawn, 3 * Self.hourNs, fullDayNs: c.mgaNs) }
    open func getSofZemanShemaGRA() -> Date? { seasonalAfter(current().sunrise, 3 * Self.hourNs) }
    open func getSofZemanBerakhothShema() -> Date? { seasonalAfter(current().sunrise, 4 * Self.hourNs) }
    open func getSofZemanAhilathHametz() -> Date? { let c = current(); return seasonalAfter(c.dawn, 4 * Self.hourNs, fullDayNs: c.mgaNs) }
    open func getSofZemanBiurHametz() -> Date? { let c = current(); return seasonalAfter(c.dawn, 5 * Self.hourNs, fullDayNs: c.mgaNs) }
    /// Chatzot: the astronomical transit.
    open func getHatzoth() -> Date? { current().hatzoth }

    /// The later of half an hour and half a seasonal hour after chatzot.
    open func getMinhaGedolah() -> Date? {
        let h = current().hatzoth
        return Self.later(h?.addingTimeInterval(30 * 60), seasonalAfter(h, 30 * Self.minuteNs))
    }

    open func getMinhaGedolahIkar() -> Date? { seasonalAfter(current().sunrise, 6.5 * Self.hourNs) }
    open func getMinchaKetana() -> Date? { seasonalAfter(current().sunrise, 9.5 * Self.hourNs) }
    open func getPlagHaminhaHalachaBrurah() -> Date? { seasonalBefore(current().sunset, 1.25 * Self.hourNs) }
    open func getPlagHaminhaYalkutYosef() -> Date? { seasonalBefore(current().nightfall, 1.25 * Self.hourNs) }
    open func getPlagHaminhaMaamarMordechi() -> Date? {
        let c = current()
        return seasonalBefore(c.nightfall, 1.25 * Self.hourNs, fullDayNs: Self.ns(c.dawn, c.nightfall))
    }

    /// The listed sunset: the elevated sunset over its own base (with a base level), else by the elevation setting.
    open func getShkiya() -> Date? { current().listedSunset }
    /// The elevated sunrise over its own base (with a base level), else the sunrise the hours start from.
    open func getElevatedSunrise() -> Date? { current().listedSunrise }
    open func getTzet() -> Date? { current().nightfall }

    open func getTzetHumra() -> Date? {
        let c = current()
        return settings.fixedMil ? c.listedSunset?.addingTimeInterval(20 * 60) : seasonalAfter(c.sunset, equinox.stringentNightfall)
    }

    public enum MultiHandle: Sendable { case pretty, lenient, stringent }

    /// Tzet Melakha (website getTzetMelakha): fixed minutes after the listed sunset (Ohr HaChaim), or the degree (Amudeh
    /// Hora'ah) moved by the haze delay, with its fallbacks (5.2 degrees, then solar midnight); two entries: "PRETTY" (the
    /// lower degree rounded up to 5 minutes, never past the other), LENIENT or STRINGENT.
    open func getTzetMelakha(_ conf: [MelakhaTzet]? = nil, multiHandle: MultiHandle = .pretty) -> ROYTzetMelakha? {
        let humra = conf ?? settings.melakha
        let c = current()
        func wrap(_ t: Date?) -> ROYTzetMelakha? { t.map { ROYTzetMelakha(time: $0, minutes: nil, degree: nil, hazeDelayMs: nil) } }
        if humra.isEmpty { return wrap(getTzetHumra()) }
        let midnight = super.getSolarMidnight()
        func afterMidnight(_ t: Date) -> Bool { midnight.map { t > $0 } ?? false }
        func degreeOffset(_ d: Double) -> Date? { super.getSunsetOffsetByDegrees(offsetZenith: AstronomicalCalendar.GEOMETRIC_ZENITH + d) }

        if (settings.fixedMil && humra.contains { $0.minutes != nil }) || (!settings.fixedMil && humra.allSatisfy { $0.degree == nil }) {
            let obj = humra.count == 1 ? humra[0] : humra.max { ($0.minutes ?? 0) < ($1.minutes ?? 0) }!
            guard let m = obj.minutes else { return nil }
            return c.listedSunset.map { ROYTzetMelakha(time: $0.addingTimeInterval(m * 60), minutes: m, degree: nil, hazeDelayMs: nil) }
        }

        if humra.count == 1 {
            let obj = humra[0]
            guard let degree = obj.degree else { return nil }
            guard let offset = degreeOffset(degree), !afterMidnight(offset) else {
                return degree > 5.2 ? getTzetMelakha([MelakhaTzet(minutes: nil, degree: 5.2)]) : wrap(midnight)
            }
            let delay = getHazeDelayMs(degree: degree)
            return ROYTzetMelakha(time: delay.map { offset.addingTimeInterval($0 / 1000) } ?? offset, minutes: obj.minutes, degree: degree,
                                  hazeDelayMs: delay)
        }

        switch multiHandle {
        case .lenient, .stringent:
            let stringentFixed = humra.max { ($0.minutes ?? 0) < ($1.minutes ?? 0) }!
            let lenientDegree = humra.min { ($0.degree ?? .infinity) < ($1.degree ?? .infinity) }!
            var degreeTzet: Date?
            if let d = lenientDegree.degree, let off = degreeOffset(d), !afterMidnight(off) { degreeTzet = withHazeDelay(off, d) }
            else { degreeTzet = midnight }
            let fixed = c.listedSunset?.addingTimeInterval((stringentFixed.minutes ?? 0) * 60)
            return wrap(multiHandle == .lenient ? Self.earlier(degreeTzet, fixed) : Self.later(degreeTzet, fixed))
        case .pretty:
            precondition(humra.count <= 2, "Too many humra objects provided for Tzet Melakha calculation, expected 1 or 2")
            var times: [Date] = []
            for obj in humra {
                var used = obj.degree ?? .nan
                var off = degreeOffset(used)
                if off == nil || afterMidnight(off!) {
                    used = 5.2
                    off = degreeOffset(used)
                    if off == nil || afterMidnight(off!) {
                        if let m = midnight { times.append(m) }
                        continue
                    }
                }
                if let t = withHazeDelay(off, used) { times.append(t) }
            }
            var unique: [Date] = []
            for t in times where !unique.contains(where: { Self.ms($0).rounded(.down) == Self.ms(t).rounded(.down) }) { unique.append(t) }
            unique.sort()
            guard let first = unique.first else { return nil }
            if unique.count == 1 { return wrap(first) }
            return wrap(min(roundedUpToFiveMinutes(first), unique[1]))
        }
    }

    /// Temporal's .round({ second, 10, trunc }).round({ minute, 5, ceil }) on the wall clock of the place.
    func roundedUpToFiveMinutes(_ t: Date) -> Date {
        let tz = geoLocation.getTimeZone()
        let offset = Double(tz.secondsFromGMT(for: t))
        var local = t.timeIntervalSince1970 + offset
        local = (local / 10).rounded(.down) * 10
        local = (local / 300).rounded(.up) * 300
        // back to an instant at the offset in effect then (Temporal's "compatible" disambiguation, outside DST changes)
        let guess = local - offset
        let offset2 = Double(tz.secondsFromGMT(for: Date(timeIntervalSince1970: guess)))
        return Date(timeIntervalSince1970: local - offset2)
    }

    /// Rabbenu Tam: 72 seasonal minutes (Amudeh Hora'ah: not before 8.5 degrees), or the earlier of that and 72 fixed
    /// minutes after the listed sunset (rtKulah).
    open func getTzetRT() -> Date? {
        let c = current()
        let fixed = c.listedSunset?.addingTimeInterval(72 * 60)
        return settings.rtKulah ? Self.earlier(c.tzethakokhavim, fixed) : c.tzethakokhavim
    }

    /// Full-disk sunrise (Halacha Berura): the whole disk above the terrain, else the netz moved by the solar diameter.
    open func testSunriseHBWorking() -> Date? {
        if let horizon = context.horizon {
            var o = settings.visibleOptions ?? VisibleOptions()
            o.limb = "full"
            let ms = calc.getVisibleSunrise(localDate, geoLocation, horizon, o)
            if ms.isFinite { return Date(timeIntervalSince1970: JS.round(ms) / 1000) }
        }
        let zenith = AstronomicalCalendar.GEOMETRIC_ZENITH - calc.getSolarRadius() + calc.getRefraction()
        guard let sea = super.getSeaLevelSunrise(), let off = super.getSunriseOffsetByDegrees(offsetZenith: zenith),
              let netz = getNetz()?.time else { return nil }
        return netz.addingTimeInterval(off.timeIntervalSince(sea))
    }

    open func getAsiTzet() -> Date? { super.getSunsetOffsetByDegrees(offsetZenith: 18 + AstronomicalCalendar.GEOMETRIC_ZENITH) }
    open func getSofZemanSeuda() -> Date? { seasonalAfter(current().sunrise, 9 * Self.hourNs) }
    open func getSofZemanMelakha() -> Date? {
        let s = current().sunset
        return Self.earlier(s?.addingTimeInterval(-2.5 * 3600), seasonalBefore(s, 2.5 * Self.hourNs))
    }

    // MARK: KosherSwift seams: the getters the app uses follow the website

    /// The sunrise the seasonal hours start from (the base level's hours pair, or by the elevation setting).
    override open func getSunriseBasedOnElevationSetting() -> Date? { current().sunrise }
    /// The sunset the seasonal hours end at. The sunset to show is ``getShkiya()`` (they differ only with a base level
    /// whose hours are counted from the sunrise's base).
    override open func getSunsetBasedOnElevationSetting() -> Date? { current().sunset }

    /// The elevated sunrise: over its own base level when the day has one, else KosherSwift's (over a sea-level horizon).
    override open func getSunrise() -> Date? { current().base != nil ? current().listedSunrise : super.getSunrise() }
    /// The elevated sunset: over its own base level when the day has one, else KosherSwift's.
    override open func getSunset() -> Date? { current().base != nil ? current().listedSunset : super.getSunset() }

    /// Chatzot is the astronomical transit on the website, also when the app asks for the half-day form.
    override open func getChatzosHayom() -> Date? { current().hatzoth }
    /// Chatzot HaLayla: the website's solar midnight.
    override open func getChatzosHalayla() -> Date? { super.getSolarMidnight() }

    /// Website getMinhaGedolah: the later of 30 minutes and half a seasonal hour after the astronomical chatzot.
    override open func getMinchaGedolaGRAGreaterThan30() -> Date? { getMinhaGedolah() }

    /// Candle lighting: candleLightingOffset minutes before the listed sunset (website: no plag hamincha floor).
    override open func getCandleLighting() -> Date? { current().listedSunset?.addingTimeInterval(-getCandleLightingOffset() * 60) }

    /// Ateret Torah / fixed Tzet Shabbat: ateretTorahSunsetOffset minutes after the listed sunset.
    override open func getTzaisAteretTorah() -> Date? { current().listedSunset?.addingTimeInterval(getAteretTorahSunsetOffset() * 60) }
    override open func getTzaisAteretTorah(minutes: Double) -> Date? { current().listedSunset?.addingTimeInterval(minutes * 60) }

    /// 72 fixed minutes after the listed sunset (Rabbenu Tam's fixed time).
    override open func getTzais72Minutes() -> Date? { current().listedSunset?.addingTimeInterval(72 * 60) }

    /// Amudeh Hora'ah Tzet Shabbat: the Tzet Melakha degree (7.165, or the settings') moved by the evening's haze, with the
    /// website's fallbacks (5.2 degrees, then solar midnight) and no 20-minute floor.
    override open func getTzaisShabbosAmudeiHoraah() -> Date? {
        let degree = settings.melakha.compactMap { $0.degree }.first ?? 7.165
        return getTzetMelakha([MelakhaTzet(minutes: nil, degree: degree)])?.time
    }

    /// The night before this morning's dawn without an 8.5-degree dawn: the website takes today's solar midnight less 24 hours.
    override open func getPreviousSolarMidnight() -> Date? { super.getSolarMidnight().map { $0.addingTimeInterval(-24 * 3600) } }
}
