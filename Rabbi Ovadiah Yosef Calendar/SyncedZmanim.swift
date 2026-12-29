//
//  SyncedZmanim.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  The weather-dependent times the app prepares for the watch and for its own widgets.
//  Compiled into the app, the widget and the watch app.
//

import Foundation
import KosherSwift
import ROYZmanimKit

/// The times of each day that depend on the weather, terrain and haze data, as the phone computed them for its place and
/// sent to the watch (the Android app's SyncedZmanim). The watch has none of those data, so where the table covers its
/// place, its calendar uses these times (`ROYSyncedDay`) and computes every zman from them. The widgets do the same with a
/// table of their own (`WidgetZmanimSync`).
///
/// Format: JSON, a string under `defaultsKey` in the settings the phone sends:
/// {"v": 2, "lat", "lon", "tz", "days": {"yyyy-MM-dd": ROYSyncedDay}, "equinox": {"yyyy-MM-dd": ROYSyncedDay}}.
/// equinox: the reference days of the degree-based times, in average air. A table from before it has none, and an app from before it
/// takes those days from "days", so both are sent.
struct SyncedZmanim: Codable {
    static let defaultsKey = "syncedZmanim"
    /// The widgets' table, in the settings they share with the app. Apart from the watch's: the app itself must not use it.
    static let widgetDefaultsKey = "widgetZmanim"
    static let version = 2
    /// The table counts for the watch's place within this distance (the phone and the watch are with the same person).
    static let maxDistanceMeters = 1000.0

    var v: Int
    var lat: Double
    var lon: Double
    var tz: String
    var days: [String: ROYSyncedDay]
    var equinox: [String: ROYSyncedDay]?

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

    /// The days' times from the data in memory or stored. `offsets`: days from today.
    static func days(_ offsets: ClosedRange<Int>, geoLocation: GeoLocation, defaults: UserDefaults, isCancelled: () -> Bool = { false }) -> [String: ROYSyncedDay] {
        let calendar = ROYZmanim.calendar(geoLocation: geoLocation, defaults: defaults)
        let today = calendar.localDate
        var days: [String: ROYSyncedDay] = [:]
        for offset in offsets where !isCancelled() {
            let date = today.plusDays(offset)
            calendar.localDate = ROYZmanimCalendar.equinox(of: date) // the Amudei Horaah zmanim need it too
            if days[calendar.localDate.description] == nil {
                days[calendar.localDate.description] = calendar.syncedDay(onlyKnownNetz: true)
            }
            calendar.localDate = date
            days[date.description] = calendar.syncedDay(onlyKnownNetz: offset < 0) // yesterday's visible sunrise has passed
        }
        return days
    }

    /// The reference days (17 March) of the prepared days' degree-based times, from the data in memory or stored.
    static func equinoxes(of days: [String: ROYSyncedDay], geoLocation: GeoLocation, defaults: UserDefaults) -> [String: ROYSyncedDay] {
        let calendar = ROYZmanim.calendar(geoLocation: geoLocation, defaults: defaults)
        var equinoxes: [String: ROYSyncedDay] = [:]
        for year in Set(days.keys.compactMap { Int($0.prefix(4)) }) {
            calendar.localDate = LocalDate(year: year, month: 3, day: 17)
            equinoxes[calendar.localDate.description] = calendar.syncedEquinox()
        }
        return equinoxes
    }

    init(geoLocation: GeoLocation, days: [String: ROYSyncedDay], equinox: [String: ROYSyncedDay]) {
        v = Self.version
        lat = geoLocation.getLatitude()
        lon = geoLocation.getLongitude()
        tz = geoLocation.getTimeZone().identifier
        self.days = days
        self.equinox = equinox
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

    init?(json: String) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard let table = json.data(using: .utf8).flatMap({ try? decoder.decode(SyncedZmanim.self, from: $0) }), table.v == Self.version else { return nil }
        self = table
    }

    private static let cacheLock = NSLock()
    private static var cachedJSON: String?
    private static var cachedTable: SyncedZmanim?

    /// The table kept in `defaults` (parsed once per new table), or nil. Thread-safe (the watch's notifications use it too).
    static func stored(in defaults: UserDefaults) -> SyncedZmanim? {
        guard let json = defaults.string(forKey: ROYZmanim.isWidget ? widgetDefaultsKey : defaultsKey), !json.isEmpty else { return nil }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if json != cachedJSON {
            cachedJSON = json
            cachedTable = SyncedZmanim(json: json)
        }
        return cachedTable
    }
}

#if os(iOS)
import WidgetKit

/// Prepares the widgets' times (`SyncedZmanim`). iOS stops a widget that uses more than about 30 MB of memory and then shows
/// only its grey placeholder; the stored terrain takes far more than that to read. So only the app reads it, and the widgets
/// compute every zman from this small table. Past its last day, or in another place, they use standard air.
enum WidgetZmanimSync {
    static let daysAfter = 14

    private static let queue = DispatchQueue(label: "widget-zmanim", qos: .utility)
    private static let lock = NSLock()
    private static var latestRequest = 0

    /// Builds the table for the place in the background from the data in memory or stored, and updates the widgets when it
    /// changed. The first days are saved at once: each day's visible sunrise can take a second, and the app may be closed.
    static func refresh(geoLocation: GeoLocation, defaults: UserDefaults) {
        guard !ROYZmanim.isWidget else { return }
        let geoLocation = geoLocation.copy()
        lock.lock()
        latestRequest += 1
        let request = latestRequest
        lock.unlock()
        let isCancelled = {
            lock.lock()
            defer { lock.unlock() }
            return request != latestRequest
        }
        queue.async {
            for days in [-1...1, -1...daysAfter] {
                let times = SyncedZmanim.days(days, geoLocation: geoLocation, defaults: defaults, isCancelled: isCancelled)
                var table = SyncedZmanim(geoLocation: geoLocation, days: times, equinox: SyncedZmanim.equinoxes(of: times, geoLocation: geoLocation, defaults: defaults))
                guard !isCancelled() else { return } // a newer request does it
                let stored = defaults.string(forKey: SyncedZmanim.widgetDefaultsKey)
                if days.upperBound < daysAfter, let old = stored.flatMap({ SyncedZmanim(json: $0) }), old.lat == table.lat, old.lon == table.lon, old.tz == table.tz {
                    table.days.merge(old.days) { new, _ in new } // the later days until theirs are ready
                    table.equinox?.merge(old.equinox ?? [:]) { new, _ in new }
                }
                guard let json = table.json(), json != stored else { continue }
                defaults.set(json, forKey: SyncedZmanim.widgetDefaultsKey)
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
    }

    /// Calls back once the tables asked for so far are saved.
    static func whenSaved(_ completion: @escaping () -> Void) {
        queue.async(execute: completion)
    }
}
#endif
