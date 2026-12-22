// ROYZmanimSettings.swift — the settings the weather, terrain and haze data and the elevation rule depend on.

import Foundation
import KosherSwift

/// The user's elevation setting as stored, so "never chosen" can be told apart from "chosen off".
public enum ElevationChoice: String, Codable, Sendable, Hashable {
    /// The user turned elevation on.
    case userOn
    /// The user turned elevation off: sea-level times and no base level, also in Israel.
    case userOff
    /// No choice made: on, unless the refraction server can't be reached; then on in Israel and off outside it.
    case unset

    /// The elevation setting in effect (the elevated sunrise and sunset; the visible sunrise doesn't depend on it): the user's
    /// choice when they made one; else on, unless the refraction server can't be reached, then on only in Israel. The one
    /// place this rule lives (the calendars and the app's stored setting use it).
    public func resolved(serverReachable: Bool = ServerReachability.isReachable, inIsrael: Bool) -> Bool {
        switch self {
        case .userOn: return true
        case .userOff: return false
        case .unset: return serverReachable || inIsrael
        }
    }
}

/// Whether the refraction server can be reached, as the last request to it found (Android's ElevationSetting
/// reportServerReachable): assumed so each time the app starts, until a request to it fails to get an answer. The elevation
/// setting's default follows it.
public enum ServerReachability {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var unreachable = false

    /// Posted (on the thread that found out) when the server becomes reachable or unreachable.
    public static let didChange = Notification.Name("ROYZmanimServerReachabilityDidChange")

    public static var isReachable: Bool { lock.lock(); defer { lock.unlock() }; return !unreachable }

    /// Whether the server answered (true) or could not be reached (false) on the last request to it.
    public static func report(_ reachable: Bool) {
        lock.lock()
        let changed = unreachable == reachable
        unreachable = !reachable
        lock.unlock()
        if changed { NotificationCenter.default.post(name: didChange, object: nil) }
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
