// NetzCountdown.swift — what the Netz countdown screen counts (the Android app's NetzActivity, commit a3c8dda): the day's
// sunrise of the chosen kind, counted down to before it and up from after it until chatzot, then down to the next day's.

import Foundation
import KosherSwift

/// Which sunrise the countdown counts to (Android's NetzActivity.SunriseKind; the same stored values).
public enum SunriseKind: String, CaseIterable, Sendable {
    /// The first glimpse of the Sun over the terrain: the website's getNetz (Rabbi Ovadiah Yosef, Yalkut Yosef).
    case anyPeak
    /// The whole disk above the terrain: the website's testSunriseHBWorking (Halacha Berura).
    case fullReveal

    /// Where the choice is kept (Android's `netzCountdownSunriseKind`).
    public static let defaultsKey = "netzCountdownSunriseKind"

    /// The stored choice; any-peak when there is none.
    public init(stored: String?) { self = stored.flatMap(SunriseKind.init(rawValue:)) ?? .anyPeak }
}

/// One day's sunrise of a kind, the chatzot after it and the hatzot halayla before it. partial: only the sunrise yet
/// (chatzot and hatzot halayla follow).
public struct NetzDay: Hashable, Sendable {
    public var sunrise: Date?
    /// The sunrise is the one seen over the terrain (else from sea level, mishor).
    public var fromTerrain: Bool
    public var chatzot: Date?
    public var hatzotHalayla: Date?
    public var partial: Bool

    public init(sunrise: Date?, fromTerrain: Bool, chatzot: Date?, hatzotHalayla: Date?, partial: Bool = false) {
        self.sunrise = sunrise; self.fromTerrain = fromTerrain; self.chatzot = chatzot; self.hatzotHalayla = hatzotHalayla
        self.partial = partial
    }
}

/// What the screen shows at a moment: counting down to a day's sunrise, or up from it (after it, until chatzot).
public struct NetzPhase: Hashable, Sendable {
    public var day: NetzDay
    public var countingUp: Bool
    public init(day: NetzDay, countingUp: Bool) { self.day = day; self.countingUp = countingUp }
}

/// The time between the countdown's sunrise and now, in whole hours, minutes and seconds.
public struct NetzClock: Hashable, Sendable {
    public var totalSeconds: Int
    public var hours: Int { totalSeconds / 3600 }
    public var minutes: Int { totalSeconds % 3600 / 60 }
    public var seconds: Int { totalSeconds % 60 }
}

public enum NetzCountdown {
    /// A date's sunrise of `kind` with the moments around it, from the place's data (`context`). Without `full`, only the
    /// sunrise: chatzot and hatzot halayla are traced through the day's air too, which the first time for a place takes a
    /// second or two each, and the countdown needn't wait for them. Computes the visible sunrise when it isn't yet (a ray
    /// trace): call it off the main thread.
    public static func day(geoLocation: GeoLocation, context: ROYZmanimContext, date: LocalDate, kind: SunriseKind,
                           full: Bool = true) -> NetzDay {
        let cal = ROYZmanimCalendar(geoLocation: geoLocation, context: context, localDate: date)
        // without a terrain horizon (or a Sun the terrain never shows) both kinds are from sea level
        let visibleSunrise = cal.getHaNetz()
        let sunrise = kind == .fullReveal ? cal.getSunriseFullDisk() : visibleSunrise ?? cal.getSeaLevelSunrise()
        if !full { return NetzDay(sunrise: sunrise, fromTerrain: visibleSunrise != nil, chatzot: nil, hatzotHalayla: nil, partial: true) }
        return NetzDay(sunrise: sunrise, fromTerrain: visibleSunrise != nil, chatzot: cal.getChatzot(),
                       hatzotHalayla: cal.getPreviousSolarMidnight())
    }

    /// Down to today's sunrise before it, up from it until chatzot, then down to tomorrow's. beforeNoon: the Sun is still
    /// east of the meridian (stands in for chatzot until it is known).
    public static func phase(today: NetzDay, tomorrow: NetzDay, now: Date, beforeNoon: Bool) -> NetzPhase {
        if let rise = today.sunrise {
            if now < rise { return NetzPhase(day: today, countingUp: false) }
            if today.partial { return NetzPhase(day: beforeNoon ? today : tomorrow, countingUp: beforeNoon) }
            if let chatzot = today.chatzot, now < chatzot { return NetzPhase(day: today, countingUp: true) }
        }
        return NetzPhase(day: tomorrow, countingUp: false)
    }

    /// The time shown: whole seconds since the sunrise when counting up, the whole seconds left (rounded up) when counting
    /// down, so the count reaches zero at the moment itself. nil without a sunrise.
    public static func clock(_ phase: NetzPhase, now: Date) -> NetzClock? {
        guard let target = phase.day.sunrise else { return nil }
        let targetMs = (target.timeIntervalSince1970 * 1000).rounded(), nowMs = (now.timeIntervalSince1970 * 1000).rounded()
        var s = abs(Int((targetMs / 1000).rounded(.down)) - Int((nowMs / 1000).rounded(.down)))
        if !phase.countingUp && targetMs - nowMs > Double(s) * 1000 { s += 1 }
        return NetzClock(totalSeconds: s)
    }

    /// The moment the sky is coloured for: now, but never earlier than the hatzot halayla before the counted sunrise
    /// (before it, the sky is hatzot halayla's).
    public static func skyTime(_ phase: NetzPhase?, now: Date) -> Date {
        if let h = phase?.day.hatzotHalayla, now < h { return h }
        return now
    }
}
