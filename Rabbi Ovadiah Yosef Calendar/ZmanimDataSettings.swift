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

    /// INTEGRATION SEAM: whether the base level (the height of the land the horizon lies on, without the mountains) is
    /// available for the place the app is set to. Always false until the base-level loader is plugged in, which keeps
    /// today's default (in Israel on, outside off). After a base level loads, call `applyUseElevationDefault()` again.
    static var isBaseLevelAvailable: () -> Bool = { false }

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
