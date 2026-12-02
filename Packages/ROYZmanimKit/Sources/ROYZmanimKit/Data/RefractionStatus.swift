import Foundation

/// What the screens show about a place's data (Android's RefractionStatus): whether its weather, terrain or haze data
/// are downloading, whether the server is still building its first terrain horizon, when the last load failed, and
/// which source each kind came from. Listeners are told on any change, on any thread.
public final class RefractionStatus: @unchecked Sendable {
    /// The three independent user switches, and what each loads.
    public enum Kind: String, CaseIterable, Sendable { case weather, terrain, haze }

    /// Where a kind of data came from in the last load of a place.
    public struct Sources: Equatable, Sendable {
        /// The forecast in use: "open-meteo-path" (profiles along the line of sight), "nws" / "open-meteo" (one
        /// temperature at the observer), "refraction-server" (the server's GFS forecast alone), "stored" (a stored
        /// forecast, no download), or nil (none: the server's climatology / monthly normals / standard air).
        public var forecast: String?
        /// The Open-Meteo model the path profiles use here, and the one where it ends ("icon_seamless", "gfs_seamless").
        public var model: String?
        public var fallbackModel: String?
        /// Monthly normals: "Open-Meteo archive (ECMWF ERA5)", or a NOAA station's name; nil when none.
        public var normals: String?
        /// The server's typical air past the forecast is in the chain.
        public var climatology: Bool
        /// Terrain: the server's area name ("Jerusalem"), "point" (a horizon for the point itself), or nil.
        public var horizon: String?
        /// Haze forecast: "cams" or "gefs"; nil when only the averages (or nothing) are in hand.
        public var hazeForecast: String?
        /// Light pollution in hand (the World Atlas via the refraction server).
        public var lightPollution: Bool
        public init(forecast: String? = nil, model: String? = nil, fallbackModel: String? = nil, normals: String? = nil,
                    climatology: Bool = false, horizon: String? = nil, hazeForecast: String? = nil, lightPollution: Bool = false) {
            self.forecast = forecast; self.model = model; self.fallbackModel = fallbackModel; self.normals = normals
            self.climatology = climatology; self.horizon = horizon; self.hazeForecast = hazeForecast; self.lightPollution = lightPollution
        }
    }

    /// One place's state.
    public struct Place: Equatable, Sendable {
        /// Kinds being downloaded now.
        public var loading: Set<Kind> = []
        /// The server is still building this place's first horizon (ask again in `horizonRetryS`).
        public var waitingForHorizon = false
        /// When the last load failed (the stored data are shown instead), epoch ms; nil once a new load starts.
        public var lastFailureAt: Double?
        public var sources = Sources()
        /// What could not be loaded in the last load, for logging.
        public var notes: [String] = []
        /// Downloading anything, or waiting for the server's horizon.
        public var isDownloading: Bool { !loading.isEmpty || waitingForHorizon }
    }

    public static let shared = RefractionStatus()

    private let lock = NSLock()
    private var places: [String: Place] = [:]
    private var listeners: [UUID: @Sendable (String) -> Void] = [:]

    public init() {}

    /// The id a place goes by here: "lat,lon" to 5 decimals (as Android's and the site's place ids).
    public static func placeId(_ lat: Double, _ lon: Double) -> String { RefractionStore.placeId(lat, lon) }

    public func place(_ lat: Double, _ lon: Double) -> Place {
        lock.lock(); defer { lock.unlock() }
        return places[Self.placeId(lat, lon)] ?? Place()
    }

    /// Whether the times of the place are still going to change (a download running or the horizon awaited).
    public func isUpdating(_ lat: Double, _ lon: Double) -> Bool { place(lat, lon).isDownloading }

    /// Called with the place id on every change. Keep the token to remove it.
    @discardableResult
    public func addListener(_ l: @escaping @Sendable (String) -> Void) -> UUID {
        let id = UUID()
        lock.lock(); listeners[id] = l; lock.unlock()
        return id
    }

    public func removeListener(_ id: UUID) { lock.lock(); listeners[id] = nil; lock.unlock() }

    func update(_ lat: Double, _ lon: Double, _ change: (inout Place) -> Void) {
        let id = Self.placeId(lat, lon)
        lock.lock()
        var p = places[id] ?? Place()
        change(&p)
        places[id] = p
        let ls = Array(listeners.values)
        lock.unlock()
        for l in ls { l(id) }
    }

    func started(_ lat: Double, _ lon: Double, _ kinds: Set<Kind>) {
        update(lat, lon) { $0.loading.formUnion(kinds); $0.lastFailureAt = nil }
    }

    func ended(_ lat: Double, _ lon: Double, _ kind: Kind) {
        update(lat, lon) { $0.loading.remove(kind) }
    }

    func finished(_ lat: Double, _ lon: Double, failedAt: Double?, waitingForHorizon: Bool, sources: Sources, notes: [String]) {
        update(lat, lon) {
            $0.loading = []
            $0.waitingForHorizon = waitingForHorizon
            if let f = failedAt { $0.lastFailureAt = f }
            $0.sources = sources
            $0.notes = notes
        }
    }
}
