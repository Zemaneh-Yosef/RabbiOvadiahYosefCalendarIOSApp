//
//  ZmanimDataSettings.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Settings and seams for the weather, terrain and haze based zmanim.
//  Compiled into the app, the widget and the watch app.
//

import Foundation
import KosherSwift
import ROYZmanimKit

// MARK: - Weather, terrain and haze switches

/// The keys of the three data switches in Settings, the same keys and defaults (all on) as Android's zmanim_preferences.xml.
/// They live in the app-group defaults (`UserDefaults.getMyUserDefaults()`), so the widget reads them too, and they are sent to the watch.
enum ZmanimDataSwitch {
    /// Weather: sunrise and sunset traced through the day's actual air (Open-Meteo and the refraction server).
    static let useRefractionData = "useRefractionData"
    /// Terrain: the visible sunrise over the terrain around the user (and the base level). Off: the sea-level sunrise.
    static let useTerrainData = "useTerrainData"
    /// Haze: the time Shabbat ends by degrees (Luach Amudei Horaah) moved by the evening's haze, by at most 15 minutes.
    static let useHazeTzet = "useHazeTzet"

    static let allKeys = [useRefractionData, useTerrainData, useHazeTzet]
    static let defaultValue = true
}

extension UserDefaults {
    /// See `ZmanimDataSwitch.useRefractionData`. On unless the user turned it off.
    var useRefractionData: Bool { dataSwitch(ZmanimDataSwitch.useRefractionData) }
    /// See `ZmanimDataSwitch.useTerrainData`. On unless the user turned it off.
    var useTerrainData: Bool { dataSwitch(ZmanimDataSwitch.useTerrainData) }
    /// See `ZmanimDataSwitch.useHazeTzet`. On unless the user turned it off.
    var useHazeTzet: Bool { dataSwitch(ZmanimDataSwitch.useHazeTzet) }

    /// `bool(forKey:)` would read a switch that was never touched as off, so this reads the stored value or the default.
    private func dataSwitch(_ key: String) -> Bool {
        return object(forKey: key) as? Bool ?? ZmanimDataSwitch.defaultValue
    }
}

// MARK: - The weather-accurate zmanim (ROYZmanimKit)

/// The one way the app, the widget and the watch get their zmanim calendar: a `ROYZmanimCalendar` (KosherSwift's zmanim
/// through the day's weather, with the visible sunrise, the base level and the evening's haze) from one
/// `ROYZmanimProvider` per process, set up from the app's own settings. On the watch, the phone's times are used where it
/// sent them (see `SyncedZmanim`).
///
/// - `calendar(geoLocation:date:defaults:)` never touches the network: it uses the data in memory, else what an earlier load
///   stored in the app group, else standard air. Use it everywhere a calendar used to be made.
/// - `load(geoLocation:defaults:force:)` loads (the stored data while current, else downloads); after it, `calendar(...)`
///   gives the new times. The zmanim screen calls it when the app becomes active, the place changes or a switch changes.
enum ROYZmanim {
    /// The app group the app and the widget share (`UserDefaults.getMyUserDefaults()`); the watch has its own container.
    static let appGroupId = "group.com.elyjacobi.Rabbi-Ovadiah-Yosef-Calendar"

    /// Where the downloaded data is kept: the app group container (the app and the widget read the same files); on the
    /// watch, the watch's own container. Re-downloadable, so under Caches.
    static let cacheDirectory: URL = {
        let fileManager = FileManager.default
        if let group = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) {
            return group.appendingPathComponent("Library/Caches/Refraction", isDirectory: true)
        }
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fileManager.temporaryDirectory
        return caches.appendingPathComponent("Refraction", isDirectory: true)
    }()

    /// Posted on the main thread when a place's data starts or stops loading (see `statusText(geoLocation:defaults:)`).
    static let statusDidChange = Notification.Name("ROYZmanimStatusDidChange")
    /// Posted on the main thread when one of the three data switches or the elevation setting changed in Settings.
    static let dataSettingsDidChange = Notification.Name("ROYZmanimDataSettingsDidChange")

    /// The provider of this process (thread-safe).
    static let provider: ROYZmanimProvider = {
        let provider = ROYZmanimProvider(cacheDirectory: ROYZmanim.cacheDirectory)
        // the visible sunrises computed, kept for the next launch and the widgets (the Android app's visible-sunrises.json)
        VisibleSunriseStore.shared = VisibleSunriseStore(directory: ROYZmanim.cacheDirectory)
        RefractionStatus.shared.addListener { _ in // the provider's status (its default)
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: ROYZmanim.statusDidChange, object: nil)
            }
        }
        return provider
    }()

    /// The place the zmanim screen shows (set by it), for `ElevationSetting.isBaseLevelAvailable`. nil in the widget and the watch.
    static var currentGeoLocation: GeoLocation?

    /// The calendar's settings from the app's keys: in Israel (default: the stored setting), the user's own elevation choice
    /// (nil = never chose: the calendar decides by the base level and Israel), and the three data switches.
    static func settings(defaults: UserDefaults, inIsrael: Bool? = nil) -> ROYZmanimSettings {
        let choice = defaults.useElevationUserChoice
        return ROYZmanimSettings(elevationChoice: choice.map { $0 ? .userOn : .userOff } ?? .unset,
                                 inIsrael: inIsrael ?? defaults.bool(forKey: "inIsrael"),
                                 weather: defaults.useRefractionData,
                                 terrain: defaults.useTerrainData,
                                 haze: defaults.useHazeTzet)
    }

    /// A calendar for a place on a date (default: today there), without network. See the type's comment.
    static func calendar(geoLocation: GeoLocation, date: Date? = nil, defaults: UserDefaults = UserDefaults.getMyUserDefaults()) -> ROYZmanimCalendar {
        let day = LocalDate(date: date ?? Date(), timeZone: geoLocation.getTimeZone())
        let calendar = provider.cachedCalendar(for: geoLocation, date: day, settings: settings(defaults: defaults))
        if let table = SyncedZmanim.stored(in: defaults), table.matches(geoLocation) {
            calendar.syncedDays = { table.days[$0.description] }
        }
        return calendar
    }

    /// Loads the place's data (the stored data while current, else the network). Never throws: missing data is standard air.
    @discardableResult
    static func load(geoLocation: GeoLocation, defaults: UserDefaults = UserDefaults.getMyUserDefaults(), force: Bool = false) async -> ROYZmanimContext {
        await provider.context(for: geoLocation, settings: settings(defaults: defaults), force: force)
    }

    /// Computes the expensive parts (visible sunrise, haze) of `days` days from `date`, so later calendars are instant.
    static func prefetch(geoLocation: GeoLocation, from date: Date = Date(), days: Int, defaults: UserDefaults = UserDefaults.getMyUserDefaults()) async {
        let day = LocalDate(date: date, timeZone: geoLocation.getTimeZone())
        await provider.prefetch(for: geoLocation, from: day, days: days, settings: settings(defaults: defaults))
    }

    // MARK: Refresh while the app is open

    /// Posted on the main thread when the shown place's data are due to be looked at again (a newer forecast run, or a
    /// retry): the screens showing them load (cheap while the data in memory are current) and redraw what changed.
    static let refreshDue = Notification.Name("ROYZmanimRefreshDue")
    /// While the data stay due (offline, or the load failed), they are asked for again this often (Android's RETRY_MS).
    static let refreshRetryInterval: TimeInterval = 10 * 60
    @MainActor private static var refreshTask: Task<Void, Never>?

    /// Starts looking for newer data while the app is in the foreground, so a screen left open (the zmanim all night, the
    /// Netz countdown) gets the newer forecast too, not only when the app is opened again (Android's refreshTick). It waits
    /// for the shown place's next refresh time (the next run of its weather models, else three hours after the download).
    @MainActor static func startRefreshing() {
        guard refreshTask == nil else { return }
        refreshTask = Task { @MainActor in
            var askedAt: Date?
            while !Task.isCancelled {
                var wait: TimeInterval = 60
                if let geo = currentGeoLocation {
                    if let next = nextRefresh(geoLocation: geo), next > Date() {
                        wait = next.timeIntervalSinceNow + 1
                        askedAt = nil
                    } else if askedAt.map({ Date().timeIntervalSince($0) >= refreshRetryInterval }) ?? true {
                        askedAt = Date()
                        NotificationCenter.default.post(name: refreshDue, object: nil)
                        // then look again in a minute, when the load has set the next time (or failed: retry later)
                    }
                }
                try? await Task.sleep(nanoseconds: UInt64(max(60, wait) * 1_000_000_000))
            }
        }
    }

    /// Stops it (the app went to the background: it looks again when it comes back).
    @MainActor static func stopRefreshing() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    /// When the place's data should be looked at again (newer forecast, retry); nil before a load in this process.
    static func nextRefresh(geoLocation: GeoLocation, defaults: UserDefaults = UserDefaults.getMyUserDefaults()) -> Date? {
        provider.nextRefresh(for: geoLocation, settings: settings(defaults: defaults))
    }

    /// For a widget timeline: loads the place's data, waiting at most `timeout` seconds, then calls back (on a background
    /// thread) with a calendar for today: the loaded data, or what is stored when the load takes longer.
    static func calendarAfterLoading(geoLocation: GeoLocation, defaults: UserDefaults = UserDefaults.getMyUserDefaults(), timeout: TimeInterval,
                                     completion: @escaping (ROYZmanimCalendar) -> Void) {
        let once = RunOnce()
        let finish = {
            once.run { completion(ROYZmanim.calendar(geoLocation: geoLocation, defaults: defaults)) }
        }
        Task.detached(priority: .utility) {
            await ROYZmanim.load(geoLocation: geoLocation, defaults: defaults)
            finish()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: finish)
    }

    /// When a widget timeline should be made again for newer data: the loader's next check (a newer forecast, a retry), or
    /// the forecast's lifetime when this process hasn't loaded; never sooner than a minute.
    static func timelineRefreshDate(geoLocation: GeoLocation, defaults: UserDefaults = UserDefaults.getMyUserDefaults()) -> Date {
        let next = nextRefresh(geoLocation: geoLocation, defaults: defaults) ?? Date().addingTimeInterval(RefractionLoader.forecastTtlMs / 1000)
        return max(next, Date().addingTimeInterval(60))
    }

    /// Whether the place has a base level, from the data in memory or stored (no network).
    static func baseLevelAvailable(geoLocation: GeoLocation, defaults: UserDefaults = UserDefaults.getMyUserDefaults()) -> Bool {
        provider.baseLevelAvailable(for: geoLocation, settings: settings(defaults: defaults))
    }

    /// What to tell the user while the place's data is loading (Android's refraction_updating / refraction_calculating_sunrise),
    /// or nil when nothing is loading.
    static func statusText(geoLocation: GeoLocation, defaults: UserDefaults = UserDefaults.getMyUserDefaults()) -> String? {
        let place = provider.status(for: geoLocation)
        guard place.isDownloading else { return nil }
        // the weather when it is used; the terrain alone (weather off) is all for the visible sunrise
        return defaults.useRefractionData ? updatingText : calculatingSunriseText
    }

    /// When the place's last load failed (epoch ms; the saved data, or standard air, are shown), nil once a new load starts.
    static func lastFailure(geoLocation: GeoLocation) -> Double? {
        provider.status(for: geoLocation).lastFailureAt
    }

    static var updatingText: String { "Updating the times with the latest weather…".localized() }
    static var calculatingSunriseText: String { "Calculating Visible Sunrise…".localized() }
    static var updateFailedText: String { "Couldn't finish updating the times. Showing them from the saved data.".localized() }

    /// Settings calls this when a data switch or the elevation setting changes: the zmanim screen reloads, which then
    /// refreshes the widgets, the notifications and the watch.
    static func dataSettingsChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: ROYZmanim.dataSettingsDidChange, object: nil)
        }
    }
}

/// Runs a block once, whichever of several threads asks first.
final class RunOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ block: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first {
            block()
        }
    }
}

// MARK: - Times synced from the phone (the watch)

/// The times of each day that depend on the weather, terrain and haze data, as the phone computed them for its place and
/// sent to the watch (the Android app's SyncedZmanim). The watch has none of those data, so where the table covers its
/// place, its calendar uses these times (`ROYSyncedDay`) and computes every zman from them.
///
/// Format: JSON, a string under `defaultsKey` in the settings the phone sends:
/// {"v": 2, "lat", "lon", "tz", "days": {"yyyy-MM-dd": ROYSyncedDay}}.
struct SyncedZmanim: Codable {
    static let defaultsKey = "syncedZmanim"
    static let version = 2
    /// The table counts for the watch's place within this distance (the phone and the watch are with the same person).
    static let maxDistanceMeters = 1000.0

    var v: Int
    var lat: Double
    var lon: Double
    var tz: String
    var days: [String: ROYSyncedDay]

    /// Whether the table was computed for this place: the same time zone, within `maxDistanceMeters`.
    func matches(_ geoLocation: GeoLocation) -> Bool {
        guard geoLocation.getTimeZone().identifier == tz else { return false }
        let radians = Double.pi / 180
        let dLat = (geoLocation.getLatitude() - lat) * radians
        let dLon = (geoLocation.getLongitude() - lon) * radians
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat * radians) * cos(geoLocation.getLatitude() * radians) * sin(dLon / 2) * sin(dLon / 2)
        let meters = 2 * 6_371_000 * asin(min(1, sqrt(a)))
        return meters <= SyncedZmanim.maxDistanceMeters
    }

    func json() -> String? {
        guard let data = try? Self.encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let cacheLock = NSLock()
    private static var cachedJSON: String?
    private static var cachedTable: SyncedZmanim?

    /// The table kept in `defaults` (parsed once per new table), or nil. Thread-safe (the watch's notifications use it too).
    static func stored(in defaults: UserDefaults) -> SyncedZmanim? {
        guard let json = defaults.string(forKey: defaultsKey), !json.isEmpty else { return nil }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if json != cachedJSON {
            cachedJSON = json
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .millisecondsSince1970
            let table = json.data(using: .utf8).flatMap { try? decoder.decode(SyncedZmanim.self, from: $0) }
            cachedTable = table?.v == version ? table : nil
        }
        return cachedTable
    }
}

// MARK: - ChaiTables leftovers

extension UserDefaults {
    /// Removes what the old ChaiTables download stored (its tables can be large): `visibleSunriseTable<place><year>`,
    /// `chaitablesLink<place>` and `useMishorSunrise<place>`. Runs once.
    func removeChaiTablesLeftovers() {
        let doneKey = "removedChaiTablesLeftovers"
        guard !bool(forKey: doneKey) else { return }
        for key in dictionaryRepresentation().keys
        where key.hasPrefix("visibleSunriseTable") || key.hasPrefix("chaitablesLink") || key.hasPrefix("useMishorSunrise") {
            removeObject(forKey: key)
        }
        set(true, forKey: doneKey)
    }
}

// MARK: - Elevation default

/// How the "use elevation" setting is stored and what it defaults to.
///
/// The maintainers' rule: the base level is always attempted to be loaded with the elevation setting, and
///  1. the user's preference is always accepted (one can turn elevation off explicitly, even in Israel);
///  2. otherwise, if the base level is available, it is loaded and elevation is on;
///  3. otherwise the default depends on being inside or outside Israel (on in Israel, off outside).
///
/// Storage: `useElevation` stays the effective value that every reader uses (zmanim screen, notifications, widget, watch),
/// and `useElevationUserChoice` is written only when the user sets elevation on or off themselves, so "chose" and
/// "never chose" can be told apart. Code that used to write the inside/outside-Israel default now calls
/// `applyUseElevationDefault`, which leaves a user's choice alone.
enum ElevationSetting {
    /// The effective setting, read everywhere with `bool(forKey:)`.
    static let effectiveKey = "useElevation"
    /// The user's own choice; absent until the user sets elevation on or off themselves.
    static let userChoiceKey = "useElevationUserChoice"
    /// Set once `migrateUseElevationUserChoiceIfNeeded` has run.
    static let migratedKey = "useElevationUserChoiceMigrated"

    /// Whether the base level (the height of the land the horizon lies on, without the mountains) is available for the
    /// place the zmanim screen shows, from the data ROYZmanimKit loaded (in memory or stored; no network). False before
    /// the first load and in the widget and the watch, which keeps the in/outside Israel default there. The zmanim screen
    /// calls `applyUseElevationDefault()` again after each load.
    static var isBaseLevelAvailable: () -> Bool = {
        guard let geoLocation = ROYZmanim.currentGeoLocation else { return false }
        return ROYZmanim.baseLevelAvailable(geoLocation: geoLocation)
    }

    /// The maintainers' rule (see above) as a pure function.
    static func resolvedUseElevation(userChoice: Bool?, baseLevelAvailable: Bool, inIsrael: Bool) -> Bool {
        if let userChoice = userChoice {
            return userChoice
        }
        if baseLevelAvailable {
            return true
        }
        return inIsrael
    }
}

extension UserDefaults {
    /// The user's own elevation choice, or nil if they never made one.
    var useElevationUserChoice: Bool? {
        return object(forKey: ElevationSetting.userChoiceKey) as? Bool
    }

    /// Whether to use elevation: the user's choice if any, else on with a base level, else on only in Israel.
    func resolvedUseElevation(baseLevelAvailable: Bool, inIsrael: Bool) -> Bool {
        return ElevationSetting.resolvedUseElevation(userChoice: useElevationUserChoice,
                                                     baseLevelAvailable: baseLevelAvailable,
                                                     inIsrael: inIsrael)
    }

    /// The user turned elevation on or off themselves: remember it as their choice and make it the effective setting.
    func setUseElevationByUser(_ useElevation: Bool) {
        set(useElevation, forKey: ElevationSetting.userChoiceKey)
        set(useElevation, forKey: ElevationSetting.effectiveKey)
    }

    /// Writes the default to the effective setting (a user's choice wins) and returns it. `inIsrael` defaults to the stored setting.
    @discardableResult
    func applyUseElevationDefault(inIsrael: Bool? = nil) -> Bool {
        let useElevation = resolvedUseElevation(baseLevelAvailable: ElevationSetting.isBaseLevelAvailable(),
                                                inIsrael: inIsrael ?? bool(forKey: "inIsrael"))
        set(useElevation, forKey: ElevationSetting.effectiveKey)
        return useElevation
    }

    /// Forgets the user's choice and goes back to the default. Returns the new effective setting.
    @discardableResult
    func resetUseElevationToDefault() -> Bool {
        removeObject(forKey: ElevationSetting.userChoiceKey)
        return applyUseElevationDefault()
    }

    /// One-time migration for installs from before `useElevationUserChoice` existed.
    ///
    /// Until now setup, the "are you in Israel" prompts and the 6.4 update wrote `useElevation` = in Israel by themselves,
    /// so a stored value equal to that may never have been chosen, and is not counted as a choice. A stored value that
    /// differs from it can only have come from the user (the menu's Use Elevation, the elevation setup, or turning it on
    /// outside Israel), so it is kept as their choice. Run after the 6.4 `massUpdateCheck`.
    func migrateUseElevationUserChoiceIfNeeded() {
        guard !bool(forKey: ElevationSetting.migratedKey) else { return }
        set(true, forKey: ElevationSetting.migratedKey)
        guard useElevationUserChoice == nil, let stored = object(forKey: ElevationSetting.effectiveKey) as? Bool else { return }
        if stored != bool(forKey: "inIsrael") {
            set(stored, forKey: ElevationSetting.userChoiceKey)
        }
    }
}
