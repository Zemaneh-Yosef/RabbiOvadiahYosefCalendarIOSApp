//
//  ZmanimDataSettings.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Settings and seams for the weather, terrain and haze based zmanim.
//  Compiled into the app, the widget and the watch app.
//

import Foundation
import KosherSwift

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
    static func time(for zmanimCalendar: ComprehensiveZmanimCalendar, defaults: UserDefaults) -> Date? {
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
