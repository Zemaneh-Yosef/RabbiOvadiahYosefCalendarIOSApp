//
//  ROYZmanim.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  The one way the app, the widget and the watch get their zmanim calendar (ROYZmanimKit).
//  Compiled into the app, the widget and the watch app.
//

import Foundation
import KosherSwift
import ROYZmanimKit

/// The one way the app, the widget and the watch get their zmanim calendar: a `ROYZmanimCalendar` (KosherSwift's zmanim
/// through the day's weather, with the visible sunrise, the base level and the evening's haze) from one
/// `ROYZmanimProvider` per process, set up from the app's own settings. On the watch and in the widgets, the times the app
/// prepared are used (see `SyncedZmanim`): neither reads the weather and terrain.
///
/// - `calendar(geoLocation:date:defaults:)` never touches the network: it uses the data in memory, else what an earlier load
///   stored in the app group, else standard air. Use it everywhere a calendar used to be made.
/// - `load(geoLocation:defaults:force:)` loads (the stored data while current, else downloads); after it, `calendar(...)`
///   gives the new times. The zmanim screen calls it when the app becomes active, the place changes or a switch changes.
enum ROYZmanim {
    /// The app group the app and the widget share (`UserDefaults.getMyUserDefaults()`); the watch has its own container.
    static let appGroupId = "group.com.elyjacobi.Rabbi-Ovadiah-Yosef-Calendar"

    /// This process is the widgets'. iOS allows it about 30 MB of memory, so it never reads or downloads the weather and
    /// terrain (see `WidgetZmanimSync`).
    static let isWidget = Bundle.main.bundlePath.hasSuffix(".appex")

    /// Where the downloaded data is kept: the app group container; on the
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

    /// The place the zmanim screen shows (set by it), for the refresh schedule. nil in the widget and the watch.
    static var currentGeoLocation: GeoLocation?

    /// The calendar's settings from the app's keys: in Israel (default: the stored setting), the user's own elevation choice
    /// (nil = never chose: on unless the refraction server can't be reached, then in Israel only), and the weather and haze
    /// switches. The terrain is always on: the visible sunrise doesn't depend on the elevation setting.
    static func settings(defaults: UserDefaults, inIsrael: Bool? = nil) -> ROYZmanimSettings {
        let choice: ElevationChoice = defaults.useElevationUserChoice.map { $0 ? .userOn : .userOff } ?? .unset
        let israel = inIsrael ?? defaults.bool(forKey: "inIsrael")
        return ROYZmanimSettings(elevationChoice: choice,
                                 inIsrael: israel,
                                 weather: defaults.useRefractionData,
                                 haze: defaults.useHazeTzet,
                                 humidity: defaults.useHumidity)
    }

    /// Set by the app (not the widget or the watch): on the main thread, a place's stored data aren't read there (that took
    /// seconds at launch, decoding the saved weather and terrain): see `calendar(geoLocation:date:defaults:)`.
    static var readsStoredDataInBackground = false
    /// Posted on the main thread when a place's stored data were read in the background: what was drawn with standard air
    /// can be drawn again.
    static let storedDataDidLoad = Notification.Name("ROYZmanimStoredDataDidLoad")
    private static let warmingLock = NSLock()
    private static var warming: Set<String> = []

    /// A calendar for a place on a date (default: today there), without network. See the type's comment. In the app, on the
    /// main thread, while the place's stored data aren't in memory yet: a calendar with standard air at once, and the data
    /// are read in the background, then `storedDataDidLoad` is posted.
    static func calendar(geoLocation: GeoLocation, date: Date? = nil, defaults: UserDefaults = UserDefaults.getMyUserDefaults()) -> ROYZmanimCalendar {
        let day = LocalDate(date: date ?? Date(), timeZone: geoLocation.getTimeZone())
        let settings = settings(defaults: defaults)
        let calendar: ROYZmanimCalendar
        if isWidget {
            calendar = provider.standardCalendar(for: geoLocation, date: day, settings: settings)
        } else if readsStoredDataInBackground && Thread.isMainThread && !provider.isInMemory(geoLocation, settings: settings) {
            readStoredData(geoLocation, settings)
            calendar = provider.standardCalendar(for: geoLocation, date: day, settings: settings)
        } else {
            calendar = provider.cachedCalendar(for: geoLocation, date: day, settings: settings)
        }
        if let table = SyncedZmanim.stored(in: defaults), table.matches(geoLocation) {
            calendar.syncedDays = { table.days[$0.description] }
            calendar.syncedEquinoxes = { table.equinox?[$0.description] }
        }
        return calendar
    }

    /// Reads a place's stored data into memory off the main thread (once at a time per place and settings), then posts
    /// `storedDataDidLoad`.
    private static func readStoredData(_ geoLocation: GeoLocation, _ settings: ROYZmanimSettings) {
        let key = "\(geoLocation.getLatitude()),\(geoLocation.getLongitude())|\(settings.hashValue)"
        warmingLock.lock()
        let started = warming.insert(key).inserted
        warmingLock.unlock()
        guard started else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            _ = provider.cachedContext(for: geoLocation, settings: settings)
            warmingLock.lock()
            warming.remove(key)
            warmingLock.unlock()
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: storedDataDidLoad, object: nil)
            }
        }
    }

    /// Loads the place's data (the stored data while current, else the network). Never throws: missing data is standard air.
    /// `quick`: a new place's as soon as its next days can be shown; `ROYZmanimProvider.horizonDidComplete` tells when the rest is in.
    @discardableResult
    static func load(geoLocation: GeoLocation, defaults: UserDefaults = UserDefaults.getMyUserDefaults(), force: Bool = false, quick: Bool = false) async -> ROYZmanimContext {
        await provider.context(for: geoLocation, settings: settings(defaults: defaults), force: force, quick: quick)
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

    /// Loads the place's data, waiting at most `timeout` seconds, then calls back (on a background thread) with a calendar
    /// for today: the loaded data, or what is stored when the load takes longer. In a widget, at once with the times the
    /// app prepared.
    static func calendarAfterLoading(geoLocation: GeoLocation, defaults: UserDefaults = UserDefaults.getMyUserDefaults(), timeout: TimeInterval,
                                     completion: @escaping (ROYZmanimCalendar) -> Void) {
        guard !isWidget else { return completion(calendar(geoLocation: geoLocation, defaults: defaults)) }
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
