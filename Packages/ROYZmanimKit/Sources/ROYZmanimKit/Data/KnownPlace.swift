import Foundation

/// The place the app already knows when it opens, before the phone gives its location: the one the user chose, else the last
/// place the phone was found at.
public struct KnownPlace: Equatable {
    public let name: String
    public let latitude: Double
    public let longitude: Double
    public let timeZone: TimeZone
    /// The phone's own location rather than a place the user chose, so a fresh location replaces it.
    public let followsDevice: Bool

    public init(name: String, latitude: Double, longitude: Double, timeZone: TimeZone, followsDevice: Bool) {
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.timeZone = timeZone
        self.followsDevice = followsDevice
    }

    /// The places a user can choose, in the order they win: the switch that turns each on, and where it is stored.
    private static let chosen: [(isOn: String, name: String, latitude: String, longitude: String, timeZone: String)] =
        [("useAdvanced", "advancedLN", "advancedLat", "advancedLong", "advancedTimezone")]
        + (1...5).map { ("useLocation\($0)", "location\($0)", "location\($0)Lat", "location\($0)Long", "location\($0)Timezone") }
        + [("useZipcode", "locationName", "lat", "long", "timezone")]

    /// Whether the app shows the phone's location rather than a place the user chose.
    public static func followsDevice(_ defaults: UserDefaults) -> Bool {
        !chosen.contains { defaults.bool(forKey: $0.isOn) }
    }

    /// nil when no place is known yet. A chosen place without coordinates is not replaced by the phone's last location:
    /// that would show times for a place the user did not choose.
    public static func saved(in defaults: UserDefaults) -> KnownPlace? {
        if let keys = chosen.first(where: { defaults.bool(forKey: $0.isOn) }) {
            return read(defaults, name: keys.name, latitude: keys.latitude, longitude: keys.longitude, timeZone: keys.timeZone, followsDevice: false)
        }
        return read(defaults, name: "lastDeviceLocationName", latitude: "lastDeviceLat", longitude: "lastDeviceLong",
                    timeZone: "lastDeviceTimezone", followsDevice: true)
    }

    private static func read(_ defaults: UserDefaults, name: String, latitude: String, longitude: String, timeZone: String, followsDevice: Bool) -> KnownPlace? {
        let lat = defaults.double(forKey: latitude), long = defaults.double(forKey: longitude)
        guard lat != 0 || long != 0 else { return nil } // never stored
        return KnownPlace(name: defaults.string(forKey: name) ?? "", latitude: lat, longitude: long,
                          timeZone: TimeZone(identifier: defaults.string(forKey: timeZone) ?? "") ?? .current, followsDevice: followsDevice)
    }
}
