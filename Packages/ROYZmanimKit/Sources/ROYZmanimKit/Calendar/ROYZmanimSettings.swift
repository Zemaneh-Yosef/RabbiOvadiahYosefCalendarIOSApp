// ROYZmanimSettings.swift — the settings the weather, terrain and haze data and the elevation rule depend on.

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

    /// The elevation setting in effect: the user's choice when they made one; else on with a base level, else on only in
    /// Israel. The one place this rule lives (the calendars and the app's stored setting use it).
    public func resolved(baseLevelAvailable: Bool, inIsrael: Bool) -> Bool {
        switch self {
        case .userOn: return true
        case .userOff: return false
        case .unset: return baseLevelAvailable || inIsrael
        }
    }
}

public struct ROYZmanimSettings: Codable, Sendable, Hashable {
    /// The user's elevation choice (see ``ElevationChoice``); resolved per place by ``ROYZmanimContext/resolvedUseElevation``.
    public var elevationChoice: ElevationChoice
    /// The place is in Israel (the default for elevation when there's no base level).
    public var inIsrael: Bool
    /// The three data switches (weather / terrain / haze), passed to the loader. Off: that data is never fetched.
    public var weather: Bool
    public var terrain: Bool
    public var haze: Bool
    /// Largest haze delay either way, minutes; nil = no cap.
    public var hazeMaxDelayMinutes: Double?
    /// Water vapour in the refraction (off, as on the website).
    public var humidity: Bool
    /// The sea surface layer over water (off, as on the website: unvalidated).
    public var seaSurfaceLayer: Bool

    public init(elevationChoice: ElevationChoice = .unset, inIsrael: Bool, weather: Bool = true, terrain: Bool = true,
                haze: Bool = true, hazeMaxDelayMinutes: Double? = 15, humidity: Bool = false, seaSurfaceLayer: Bool = false) {
        self.elevationChoice = elevationChoice; self.inIsrael = inIsrael
        self.weather = weather; self.terrain = terrain; self.haze = haze
        self.hazeMaxDelayMinutes = hazeMaxDelayMinutes; self.humidity = humidity; self.seaSurfaceLayer = seaSurfaceLayer
    }

    /// The loader options for these settings.
    public var loaderOptions: RefractionLoader.Options {
        RefractionLoader.Options(weather: weather, terrain: terrain, haze: haze, humidity: humidity, seaSurface: seaSurfaceLayer)
    }
}
