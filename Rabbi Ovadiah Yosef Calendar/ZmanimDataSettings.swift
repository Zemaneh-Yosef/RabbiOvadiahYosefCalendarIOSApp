//
//  ZmanimDataSettings.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  The weather, terrain and haze switches, and the cleanup of the old ChaiTables data.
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

    /// Humidity: water vapour in the weather's refraction (dew points from Open-Meteo, downloaded only while on). Off by
    /// default, unlike the switches above: the same key and default as Android's and the website's refrHumidity.
    static let refrHumidity = "refrHumidity"
}

extension UserDefaults {
    /// See `ZmanimDataSwitch.useRefractionData`. On unless the user turned it off.
    var useRefractionData: Bool { dataSwitch(ZmanimDataSwitch.useRefractionData) }
    /// See `ZmanimDataSwitch.useTerrainData`. On unless the user turned it off.
    var useTerrainData: Bool { dataSwitch(ZmanimDataSwitch.useTerrainData) }
    /// See `ZmanimDataSwitch.useHazeTzet`. On unless the user turned it off.
    var useHazeTzet: Bool { dataSwitch(ZmanimDataSwitch.useHazeTzet) }
    /// See `ZmanimDataSwitch.refrHumidity`. Off unless the user turned it on.
    var useHumidity: Bool { bool(forKey: ZmanimDataSwitch.refrHumidity) }

    /// `bool(forKey:)` would read a switch that was never touched as off, so this reads the stored value or the default.
    private func dataSwitch(_ key: String) -> Bool {
        return object(forKey: key) as? Bool ?? ZmanimDataSwitch.defaultValue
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
