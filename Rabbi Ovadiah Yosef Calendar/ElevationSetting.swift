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

/// The elevation setting: whether sunrise and sunset, and the zmanim counted from them, are the elevated ones (the ground elevation
/// of each location, over its base level) or the sea-level (mishor) ones. The visible sunrise doesn't depend on it.
///
/// Until the user sets it, it is on, unless the refraction server could not be reached: then it falls back to the old default,
/// on in Israel and off outside it (ElevationChoice.resolved; ServerReachability). The server is assumed reachable each time
/// the app starts, until a request to it fails.
///
/// Storage: the user's choice is stored under Android's new key, `useGroundAndHorizonElevation`, written only when the user
/// sets it themselves. `useElevation` stays the effective value that every reader uses (zmanim screen, notifications, widget,
/// watch), rewritten from the choice and the default. The switches and keys it replaces ("useTerrainData", and the old choice
/// key "useElevationUserChoice") are removed on start, so everyone starts from the new default.
enum ElevationSetting {
    /// The effective setting, read everywhere with `bool(forKey:)`.
    static let effectiveKey = "useElevation"
    /// The user's own choice (Android's ElevationSetting.KEY); absent until the user sets elevation on or off themselves.
    static let userChoiceKey = "useGroundAndHorizonElevation"
    /// The keys of the old switches and choice, removed so they are reset for everyone.
    static let retiredKeys = ["useTerrainData", "useElevationUserChoice", "useElevationUserChoiceMigrated"]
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

    /// Writes the setting in effect (the user's choice, else the default) to the effective key and returns it. `inIsrael`
    /// defaults to the stored setting.
    @discardableResult
    func applyUseElevationDefault(inIsrael: Bool? = nil) -> Bool {
        // the rule itself is ROYZmanimKit's (ElevationChoice.resolved), as the calendars use it
        let useElevation = ROYZmanim.settings(defaults: self, inIsrael: inIsrael).elevationChoice
            .resolved(inIsrael: inIsrael ?? bool(forKey: "inIsrael"))
        set(useElevation, forKey: ElevationSetting.effectiveKey)
        return useElevation
    }

    /// Forgets the user's choice and goes back to the default. Returns the new effective setting.
    @discardableResult
    func resetUseElevationToDefault() -> Bool {
        removeObject(forKey: ElevationSetting.userChoiceKey)
        return applyUseElevationDefault()
    }

    /// Removes the old switches and choice (`ElevationSetting.retiredKeys`), so they are reset for everyone (Android's
    /// removeRetiredKeys), and writes the new default.
    func removeRetiredElevationKeys() {
        for key in ElevationSetting.retiredKeys where object(forKey: key) != nil {
            removeObject(forKey: key)
        }
        applyUseElevationDefault()
    }
}
