// ROYZmanimProvider.swift — the one entry point for the app: loads (or reads the stored) weather, terrain and haze data
// for a place and hands back ROYZmanimCalendars with them. The calendar decides useElevation itself (the user's choice and
// the place's base level): don't set it.

import Foundation
import KosherSwift

/// Loads a place's weather, terrain and haze data and makes calendars with them.
/// One per app (and one per extension process); thread-safe.
public final class ROYZmanimProvider: @unchecked Sendable {
    public let loader: RefractionLoader
    public let status: RefractionStatus
    private let env: DataEnvironment

    private struct Entry {
        var context: ROYZmanimContext; var loadedAt: Double?; var recheckMs: Double?
        /// The height its load asked the base level for; nil: elevation was off.
        var heightM: Double? = nil
        /// The whole of a horizon only partly here, being downloaded.
        var rest: Task<Void, Never>? = nil
    }
    /// Posted on the main thread when the rest of a place's horizon arrived after its first days' (`context(for:settings:force:quick:)`):
    /// days past the forecast have a visible sunrise now.
    public static let horizonDidComplete = Notification.Name("ROYZmanimHorizonDidComplete")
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

    /// The height a calendar for the place measures its base level from; nil: elevation is off.
    private static func heightM(_ geo: GeoLocation, _ s: ROYZmanimSettings) -> Double? {
        s.elevationChoice.resolved(inIsrael: s.inIsrael) ? geo.getElevation() : nil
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
    /// `quick`: on a place's first visit, as soon as the horizon has the forecast's days; the rest is downloaded after it
    /// (`horizonDidComplete`).
    public func context(for geo: GeoLocation, settings: ROYZmanimSettings, force: Bool = false, quick: Bool = false) async -> ROYZmanimContext {
        let c = await load(geo, settings, force: force, quick: quick)
        guard !quick, c.horizon?.window != nil, let rest = entry(Self.key(geo, settings))?.rest else { return c }
        await rest.value
        let key = Self.key(geo, settings)
        return entry(key).map { adapt($0, settings, key) } ?? c
    }

    private func load(_ geo: GeoLocation, _ settings: ROYZmanimSettings, force: Bool, quick: Bool) async -> ROYZmanimContext {
        let key = Self.key(geo, settings)
        let now = env.now()
        if !force, let e = entry(key), let at = e.loadedAt, let wait = e.recheckMs, now < at + wait {
            var lacksBase = false
            // the data don't depend on the elevation; the place's own base level does (nothing is asked while it is kept)
            if let h = Self.heightM(geo, settings), let set = e.context.horizon {
                _ = await loader.ownBases.load(geo.getLatitude(), geo.getLongitude(), heightM: h, set: set, announce: true)
                // elevation switched on, and its base level can't be had: the horizon has none in its place, so the loader gets one that does
                lacksBase = set.baseLeftOut == true && set.carriesBase && e.heightM != h
                    && loader.ownBases.find(geo.getLatitude(), geo.getLongitude(), heightM: h, set: set) == nil
                    && loader.ownBases.standIn(geo.getLatitude(), geo.getLongitude(), set: set) == nil
            }
            if !lacksBase { return adapt(entry(key) ?? e, settings, key) }
        }
        if !settings.weather && !settings.terrain && !settings.haze {
            let c = ROYZmanimContext.standard(settings)
            store(key, Entry(context: c, loadedAt: now, recheckMs: .infinity))
            return c
        }
        var options = settings.loaderOptions
        options.force = force
        options.heightM = Self.heightM(geo, settings)
        options.quick = quick
        let data = await loader.load(geo.getLatitude(), geo.getLongitude(), options: options)
        let c = ROYZmanimContext(settings: settings, data: data, ownBases: loader.ownBases)
        let rest = data.loadRest.map { load in
            Task { [weak self] in
                let whole = await load()
                guard let self = self else { return }
                guard let whole = whole else { return self.askAgainSoon(key) }
                guard self.complete(key, with: whole) else { return }
                DispatchQueue.main.async { NotificationCenter.default.post(name: Self.horizonDidComplete, object: nil) }
            }
        }
        store(key, Entry(context: c, loadedAt: env.now(), recheckMs: data.recheckMs(now: env.now()), heightM: options.heightM, rest: rest))
        return c
    }

    /// The rest of a horizon didn't come: the place is asked for again as one still being computed is.
    private func askAgainSoon(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        guard var e = entries[key], e.context.horizon?.window != nil, let at = e.loadedAt else { return }
        e.recheckMs = min(e.recheckMs ?? .infinity, env.now() - at + RefractionLoader.minRecheckMs)
        entries[key] = e
    }

    /// Puts the whole horizon in place of the part an entry has; false when it has another by now.
    private func complete(_ key: String, with whole: HorizonSet) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard var e = entries[key], e.context.horizon?.window != nil else { return false }
        e.context = e.context.with(whole: whole)
        entries[key] = e
        return true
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
        let c = ROYZmanimContext(settings: settings, cached: loader.readCached(geo.getLatitude(), geo.getLongitude()), ownBases: loader.ownBases)
        store(key, Entry(context: c, loadedAt: nil, recheckMs: nil))
        return c
    }

    /// Whether the place's data are in memory, so ``cachedContext(for:settings:)`` returns at once (no stored files to read).
    public func isInMemory(_ geo: GeoLocation, settings: ROYZmanimSettings) -> Bool {
        entry(Self.key(geo, settings)) != nil
    }

    /// A calendar with standard air (no weather, terrain or haze), for the moment before the stored data are read.
    public func standardCalendar(for geo: GeoLocation, date: LocalDate, settings: ROYZmanimSettings) -> ROYZmanimCalendar {
        ROYZmanimCalendar(geoLocation: geo, context: .standard(settings), localDate: date)
    }

    public func cachedCalendar(for geo: GeoLocation, date: LocalDate, settings: ROYZmanimSettings) -> ROYZmanimCalendar {
        ROYZmanimCalendar(geoLocation: geo, context: cachedContext(for: geo, settings: settings), localDate: date)
    }

    // MARK: Conveniences

    /// The visible sunrise for a date (nil when the place has no terrain data or the Sun isn't seen to rise).
    public func visibleSunrise(for geo: GeoLocation, date: LocalDate, settings: ROYZmanimSettings) async -> Date? {
        await calendar(for: geo, date: date, settings: settings).getHaNetz()
    }

    /// Whether the place has a base level, from the data in memory or stored (no network).
    public func baseLevelAvailable(for geo: GeoLocation, settings: ROYZmanimSettings) -> Bool {
        cachedContext(for: geo, settings: settings).baseLevelAvailable
    }

    /// The elevation setting in effect at a place, from the data in memory or stored.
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
            _ = cal.getHaNetz()
            _ = cal.getSunriseBasedOnElevationSetting() // the day's base level
            _ = cal.getDegreeTzetWithHaze(degree: 7.165)
        }
    }

    /// Forget the data in memory (e.g. on a memory warning or after the user moved).
    public func clearMemory() { lock.lock(); entries = [:]; lock.unlock() }
}
