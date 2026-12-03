//
//  ElevationSetting.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  How the "use elevation" setting is stored and what it defaults to.
//  Compiled into the app, the widget and the watch app.
//

import Foundation
import KosherSwift
import ROYZmanimKit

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

}

extension UserDefaults {
    /// The user's own elevation choice, or nil if they never made one.
    var useElevationUserChoice: Bool? {
        return object(forKey: ElevationSetting.userChoiceKey) as? Bool
    }

    /// The user turned elevation on or off themselves: remember it as their choice and make it the effective setting.
    func setUseElevationByUser(_ useElevation: Bool) {
        set(useElevation, forKey: ElevationSetting.userChoiceKey)
        set(useElevation, forKey: ElevationSetting.effectiveKey)
    }

    /// Writes the default to the effective setting (a user's choice wins) and returns it. `inIsrael` defaults to the stored setting.
    @discardableResult
    func applyUseElevationDefault(inIsrael: Bool? = nil) -> Bool {
        // the rule itself is ROYZmanimKit's (ElevationChoice.resolved), as the calendars use it
        let useElevation = ROYZmanim.settings(defaults: self, inIsrael: inIsrael).elevationChoice
            .resolved(baseLevelAvailable: ElevationSetting.isBaseLevelAvailable(), inIsrael: inIsrael ?? bool(forKey: "inIsrael"))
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
