// ROYZmanimProvider.swift — the one entry point for the app: loads (or reads the stored) refraction data for a place and
// hands back ROYZmanimCalendars that give the website's zmanim.
//
// How the app's zmanim map to it (ZmanimFactory; Ohr HaChaim = LuachAmudeiHoraah off, AH = on). Call these on the
// ROYZmanimCalendar; rows marked * replace an app helper (an extension in Extensions.swift: statically dispatched, so the
// calendar cannot override it; delete it or point it here).
//
//   App row                      Ohr HaChaim getter                        Amudeh Hora'ah getter                         website
//   Alot / fast starts           getAlos72Zmanis                           getAlosAmudeiHoraah                           getAlotHashahar
//   Talit & Tefilin (60 / 66)    getMisheyakir60/66MinutesZmanis           getMisheyakir60/66AmudeiHoraah                getMisheyakir / getEarlyMisheyakir
//   HaNetz *                     getNetz() (replaces ChaiTables; .isVisible false = the sea-level/listed fallback)      getNetz
//   HaNetz (Mishor)              getSeaLevelSunrise                        same                                          (getNetz's fallback)
//   HaNetz (elevated)            getSunrise (= getElevatedSunrise when elevation is on)                                 getElevatedSunrise
//   Shma MGA                     getSofZmanShmaMGA72MinutesZmanis          getSofZmanShmaMGA72MinutesZmanisAmudeiHoraah  getSofZemanShemaMGA
//   Shma GRA / Birkat Hachama    getSofZmanShmaGRA                         same                                          getSofZemanShemaGRA
//   Brachot Shma                 getSofZmanTfilaGRA                        same                                          getSofZemanBerakhothShema
//   Achilat / Biur Chametz       getSofZmanTfilaMGA72MinutesZmanis /       getSofZmanAchilatChametzAmudeiHoraah /        getSofZemanAhilathHametz /
//                                getSofZmanBiurChametzMGA72MinutesZmanis   getSofZmanBiurChametzMGAAmudeiHoraah          getSofZemanBiurHametz
//   Chatzot *                    getChatzosHayom (not the app's half-day getChatzot)                                    getHatzoth
//   Mincha Gedola *              getMinchaGedolaGRAGreaterThan30 (not the app's getMinchaGedolaGreaterThan30)           getMinhaGedolah
//   Mincha Ketana                getMinchaKetanaGRA                        same                                          getMinchaKetana
//   Plag (Halacha Berurah)       getPlagHaminchaGRA                        same                                          getPlagHaminhaHalachaBrurah
//   Plag (Yalkut Yosef)          getPlagHaminchaYalkutYosef                getPlagHaminchaYalkutYosefAmudeiHoraah        getPlagHaminhaYalkutYosef
//   Candle lighting *            getCandleLighting (the class's; the app's extension of the same name shadows it)      getCandleLighting
//   Sunset / Tisha B'Av starts * getShkiya (not getSunsetBasedOnElevationSetting: with a base level the hours may
//                                end at another sunset than the one shown)                                            getShkiya
//   Tzeit Hacochavim             getTzais13Point5MinutesZmanis             getTzaisAmudeiHoraah                          getTzet
//   Tzeit L'Chumra / fast ends / getTzetHumra * (the app's getTzeit20MinutesZmanit is 20 SEASONAL minutes; the website's
//   2nd-night YT candles         Ohr HaChaim value is 20 FIXED minutes)    getTzaisAmudeiHoraahLChumra                   getTzetHumra
//   Shabbat / Chag ends          getTzaisAteretTorah (ateretTorahSunsetOffset = shabbatOffset)                         getTzetMelakha
//                                                                          getTzaisShabbosAmudeiHoraah * (haze delay)
//   Rabbeinu Tam                 getTzais72Zmanis                          getTzais72ZmanisAmudeiHoraahLkulah            getTzetRT (rtKulah)
//   Chatzot Layla *              getChatzosHalayla / getSolarMidnight (not getSolarMidnightIfSunTransitNil)            getSolarMidnight
//
// The calendar decides useElevation itself (settings.elevationChoice + the place's base level): don't set it.

import Foundation
import KosherSwift

/// Loads a place's refraction data (weather, terrain, haze) and makes calendars that give the website's zmanim.
/// One per app (and one per extension process); thread-safe.
public final class ROYZmanimProvider: @unchecked Sendable {
    public let loader: RefractionLoader
    public let status: RefractionStatus
    private let env: DataEnvironment

    private struct Entry { var context: ROYZmanimContext; var loadedAt: Double?; var recheckMs: Double? }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    /// - cacheDirectory: where the downloaded data is kept (an app-group container, so the widget and the watch
    ///   extension's host can read what the app loaded).
    public init(cacheDirectory: URL, environment: DataEnvironment = DataEnvironment(), status: RefractionStatus = .shared) {
        env = environment
        self.status = status
        loader = RefractionLoader(environment: environment, cache: FileRefractionCache(directory: cacheDirectory), status: status)
    }

    /// With another store (tests: MemoryRefractionCache).
    public init(cache: RefractionCache, environment: DataEnvironment = DataEnvironment(), status: RefractionStatus = .shared) {
        env = environment
        self.status = status
        loader = RefractionLoader(environment: environment, cache: cache, status: status)
    }

    private static func key(_ geo: GeoLocation, _ s: ROYZmanimSettings) -> String {
        "\(RefractionStatus.placeId(geo.getLatitude(), geo.getLongitude()))|\(s.weather)\(s.terrain)\(s.haze)\(s.humidity)\(s.seaSurfaceLayer)"
    }

    private func entry(_ key: String) -> Entry? { lock.lock(); defer { lock.unlock() }; return entries[key] }
    private func store(_ key: String, _ e: Entry) { lock.lock(); entries[key] = e; lock.unlock() }

    /// The context for these settings from an entry (keeps its ray traces when only zmanim settings changed).
    private func adapt(_ e: Entry, _ settings: ROYZmanimSettings, _ key: String) -> ROYZmanimContext {
        if e.context.settings == settings { return e.context }
        let c = e.context.with(settings: settings)
        var n = e; n.context = c
        store(key, n)
        return c
    }

    // MARK: Loading

    /// The data for a place: what is in memory while it is current (until the loader's next model run / retry time),
    /// else loaded (from storage when current, else the network). Never throws: missing data means standard air.
    public func context(for geo: GeoLocation, settings: ROYZmanimSettings, force: Bool = false) async -> ROYZmanimContext {
        let key = Self.key(geo, settings)
        let now = env.now()
        if !force, let e = entry(key), let at = e.loadedAt, let wait = e.recheckMs, now < at + wait {
            return adapt(e, settings, key)
        }
        if !settings.weather && !settings.terrain && !settings.haze {
            let c = ROYZmanimContext.standard(settings)
            store(key, Entry(context: c, loadedAt: now, recheckMs: .infinity))
            return c
        }
        var options = settings.loaderOptions
        options.force = force
        let data = await loader.load(geo.getLatitude(), geo.getLongitude(), options: options)
        let c = ROYZmanimContext(settings: settings, data: data)
        store(key, Entry(context: c, loadedAt: env.now(), recheckMs: data.recheckMs(now: env.now())))
        return c
    }

    /// A calendar for a place and date, its data loaded as ``context(for:settings:force:)`` does.
    public func calendar(for geo: GeoLocation, date: LocalDate, settings: ROYZmanimSettings, force: Bool = false) async -> ROYZmanimCalendar {
        ROYZmanimCalendar(geoLocation: geo, context: await context(for: geo, settings: settings, force: force), localDate: date)
    }

    /// Without network (widgets, notifications, the watch): the data in memory, else what earlier loads stored, else
    /// standard air. Ray tracing still happens here on first use of a date (tens of milliseconds); prefetch() does it ahead.
    public func cachedContext(for geo: GeoLocation, settings: ROYZmanimSettings) -> ROYZmanimContext {
        let key = Self.key(geo, settings)
        if let e = entry(key) { return adapt(e, settings, key) }
        let c = ROYZmanimContext(settings: settings, cached: loader.readCached(geo.getLatitude(), geo.getLongitude()))
        store(key, Entry(context: c, loadedAt: nil, recheckMs: nil))
        return c
    }

    public func cachedCalendar(for geo: GeoLocation, date: LocalDate, settings: ROYZmanimSettings) -> ROYZmanimCalendar {
        ROYZmanimCalendar(geoLocation: geo, context: cachedContext(for: geo, settings: settings), localDate: date)
    }

    // MARK: Conveniences

    /// The visible sunrise for a date (nil when the place has no terrain data or the Sun isn't seen to rise).
    public func visibleSunrise(for geo: GeoLocation, date: LocalDate, settings: ROYZmanimSettings) async -> Date? {
        let netz = await calendar(for: geo, date: date, settings: settings).getNetz()
        return netz?.isVisible == true ? netz?.time : nil
    }

    /// Whether the place has a base level, from the data in memory or stored (no network).
    public func baseLevelAvailable(for geo: GeoLocation, settings: ROYZmanimSettings) -> Bool {
        cachedContext(for: geo, settings: settings).baseLevelAvailable
    }

    /// The elevation setting in effect at a place (the maintainers' rule), from the data in memory or stored.
    public func resolvedUseElevation(for geo: GeoLocation, settings: ROYZmanimSettings) -> Bool {
        cachedContext(for: geo, settings: settings).resolvedUseElevation
    }

    /// What is loading, what failed, and where the data came from (for a status line).
    public func status(for geo: GeoLocation) -> RefractionStatus.Place { status.place(geo.getLatitude(), geo.getLongitude()) }

    /// When to look for newer data for this place (the loader's schedule); nil before the first load.
    public func nextRefresh(for geo: GeoLocation, settings: ROYZmanimSettings) -> Date? {
        guard let e = entry(Self.key(geo, settings)), let at = e.loadedAt, let wait = e.recheckMs, wait.isFinite else { return nil }
        return Date(timeIntervalSince1970: (at + wait) / 1000)
    }

    /// Load the data and compute the next `days` days' expensive parts (visible sunrise, base levels, haze), so later
    /// calendars (also cachedCalendar in this process) are instant. For a background refresh task.
    public func prefetch(for geo: GeoLocation, from date: LocalDate, days: Int, settings: ROYZmanimSettings) async {
        let cal = await calendar(for: geo, date: date, settings: settings)
        for i in 0..<max(0, days) {
            cal.localDate = date.plusDays(i)
            _ = cal.getNetz()
            _ = cal.getTzetMelakha()
        }
    }

    /// Forget the data in memory (e.g. on a memory warning or after the user moved).
    public func clearMemory() { lock.lock(); entries = [:]; lock.unlock() }
}
