//
//  ZmanimDataSettings.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Settings and seams for the weather, terrain and haze based zmanim.
//  Compiled into the app, the widget and the watch app.
//

import Foundation
import KosherSwift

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

// MARK: - Visible sunrise seam

/// Where the visible sunrise (the sun's first light over the terrain horizon) comes from.
///
/// INTEGRATION SEAM: this replaced the ChaiTables download. Until the terrain-horizon calculator is plugged in,
/// `VisibleSunrise.source` is `UnavailableVisibleSunriseSource`, so every caller falls back to the sea-level sunrise,
/// exactly as the app did for a place without downloaded ChaiTables. To plug it in, set `VisibleSunrise.source`
/// (in the app, the widget and the watch) to a type that conforms to this protocol.
protocol VisibleSunriseSource {
    /// The visible sunrise on `zmanimCalendar.workingDate` at `zmanimCalendar.geoLocation`, or nil when there is none
    /// (no horizon data yet, offline, or the sun does not clear the horizon that day).
    func visibleSunrise(for zmanimCalendar: ComprehensiveZmanimCalendar, defaults: UserDefaults) -> Date?
}

/// The source used until the terrain-horizon calculator is integrated: never has a visible sunrise.
struct UnavailableVisibleSunriseSource: VisibleSunriseSource {
    func visibleSunrise(for zmanimCalendar: ComprehensiveZmanimCalendar, defaults: UserDefaults) -> Date? {
        return nil
    }
}

enum VisibleSunrise {
    /// The one place the visible sunrise comes from. See `VisibleSunriseSource`.
    static var source: VisibleSunriseSource = UnavailableVisibleSunriseSource()

    /// The visible sunrise for the calendar's date and place, or nil to show the sea-level (mishor) sunrise instead.
    /// Always nil while the terrain switch is off.
    static func time(for zmanimCalendar: ComprehensiveZmanimCalendar, defaults: UserDefaults) -> Date? {
        guard defaults.useTerrainData else { return nil }
        return source.visibleSunrise(for: zmanimCalendar, defaults: defaults)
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
