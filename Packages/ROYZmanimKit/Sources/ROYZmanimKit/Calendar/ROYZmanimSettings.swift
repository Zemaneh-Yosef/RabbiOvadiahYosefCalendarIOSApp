// ROYZmanimSettings.swift — the website's ZemanimConfig options (core/zmanimSettings.js ZemanimOptions) in the app's
// terms, with the maintainers' two deviations from the website: the base level is on, and the elevation rule below.

import Foundation
import KosherSwift

/// The user's elevation setting as stored, so "never chosen" can be told apart from "chosen off".
public enum ElevationChoice: String, Codable, Sendable, Hashable {
    /// The user turned elevation on.
    case userOn
    /// The user turned elevation off: sea-level times and no base level, also in Israel.
    case userOff
    /// No choice made: on where the place has a base level, else on in Israel and off outside it.
    case unset
}

/// One Tzet Melakha stringency (ROYZmanim.js melakhaTzet): fixed minutes after sunset and / or a degree below the horizon.
/// nil is the website's null.
public struct MelakhaTzet: Codable, Sendable, Hashable {
    public var minutes: Double?
    public var degree: Double?
    public init(minutes: Double?, degree: Double?) { self.minutes = minutes; self.degree = degree }
}

/// Everything the calendar takes from the settings (the website's ZemanimOptions), as plain values.
public struct ROYZmanimSettings: Codable, Sendable, Hashable {
    /// The user's elevation choice (see ``ElevationChoice``); resolved per place by ``ROYZmanimCalendar/resolvedUseElevation``.
    public var elevationChoice: ElevationChoice
    /// The place is in Israel (the default for elevation when there's no base level).
    public var inIsrael: Bool
    /// Ohr HaChaim: dawn, nightfall and Rabbenu Tam in seasonal minutes (the app's LuachAmudeiHoraah off). false = Amudeh
    /// Hora'ah: the same offsets as degrees found at the equinox in Israel (website `fixedMil`).
    public var fixedMil: Bool
    /// Rabbenu Tam: the earlier of 72 seasonal and 72 fixed minutes (website default true). The app's Ohr HaChaim mode
    /// shows the seasonal time only (false); its Amudeh Hora'ah mode the earlier (true).
    public var rtKulah: Bool
    /// Candle lighting, minutes before the listed sunset.
    public var candleLighting: Double
    /// Tzet Melakha (end of Shabbat / Yom Tov): one entry, or two for the "PRETTY" handling (ROYZmanim.getTzetMelakha).
    public var melakha: [MelakhaTzet]
    /// Move Tzet Melakha by degrees by the evening's haze (website default on).
    public var hazeTzet: Bool
    /// Largest haze delay either way, minutes (website default 15); nil = no cap.
    public var hazeMaxDelayMinutes: Double?
    /// Water vapour in the refraction (website default off).
    public var humidity: Bool
    /// The sea surface layer over water (website default off, unvalidated).
    public var seaSurfaceLayer: Bool
    /// The three data switches (weather / terrain / haze), passed to the loader. Off: that data is never fetched.
    public var weather: Bool
    public var terrain: Bool
    public var haze: Bool
    /// Passed to the visible sunrise (website config.visibleOptions; default none).
    public var visibleOptions: VisibleOptions?

    public init(elevationChoice: ElevationChoice = .unset, inIsrael: Bool, fixedMil: Bool, rtKulah: Bool = true,
                candleLighting: Double = 20, melakha: [MelakhaTzet] = [MelakhaTzet(minutes: 30, degree: 7.165)],
                hazeTzet: Bool = true, hazeMaxDelayMinutes: Double? = 15, humidity: Bool = false, seaSurfaceLayer: Bool = false,
                weather: Bool = true, terrain: Bool = true, haze: Bool = true, visibleOptions: VisibleOptions? = nil) {
        self.elevationChoice = elevationChoice; self.inIsrael = inIsrael; self.fixedMil = fixedMil; self.rtKulah = rtKulah
        self.candleLighting = candleLighting; self.melakha = melakha; self.hazeTzet = hazeTzet
        self.hazeMaxDelayMinutes = hazeMaxDelayMinutes; self.humidity = humidity; self.seaSurfaceLayer = seaSurfaceLayer
        self.weather = weather; self.terrain = terrain; self.haze = haze; self.visibleOptions = visibleOptions
    }

    /// The settings the iOS app's switches give.
    /// - amudeiHoraah: the app's "LuachAmudeiHoraah".
    /// - useElevation: the app's stored "useElevation", nil when the user never chose (unset).
    /// - shabbatOffset: ZmanimFactory.shabbatOffset (30 in Israel, else 40, or the user's); the Ohr HaChaim Tzet Melakha.
    /// - overrideRT: the app's "overrideRTZman" (Rabbenu Tam seasonal only, also in Amudeh Hora'ah mode).
    public static func app(amudeiHoraah: Bool, inIsrael: Bool, useElevation: Bool?, candleLightingOffset: Int = 20,
                           shabbatOffset: Int, overrideRT: Bool = false) -> ROYZmanimSettings {
        ROYZmanimSettings(elevationChoice: useElevation.map { $0 ? .userOn : .userOff } ?? .unset, inIsrael: inIsrael,
                          fixedMil: !amudeiHoraah, rtKulah: amudeiHoraah && !overrideRT,
                          candleLighting: Double(candleLightingOffset),
                          melakha: [MelakhaTzet(minutes: Double(shabbatOffset), degree: 7.165)])
    }

    /// The loader options for these settings.
    public var loaderOptions: RefractionLoader.Options {
        RefractionLoader.Options(weather: weather, terrain: terrain, haze: haze, humidity: humidity, seaSurface: seaSurfaceLayer)
    }

    /// The degree the haze is read at when none is given (ROYZmanim.hazeDegree): the lowest Tzet Melakha degree, else 7.165.
    var hazeDegree: Double {
        melakha.compactMap { $0.degree }.filter { $0.isFinite }.min() ?? 7.165
    }
}
