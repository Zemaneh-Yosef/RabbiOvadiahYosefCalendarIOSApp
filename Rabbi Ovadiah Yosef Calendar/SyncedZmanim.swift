//
//  SyncedZmanim.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  The weather-dependent times the phone sends the watch.
//  Compiled into the app, the widget and the watch app.
//

import Foundation
import KosherSwift
import ROYZmanimKit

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
