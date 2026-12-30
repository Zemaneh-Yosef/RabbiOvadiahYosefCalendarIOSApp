import Foundation

/// The base level's candidates for a person's own place and eye (the refraction server's /v1/base), in the directions of every
/// sunrise and sunset. `askedHeightM`: the height they were asked for, the calendar's elevation; the eye they are for is `point`'s
/// height (the ground's, for land below sea level kept at 0 m). `base`: the server's base settings.
public final class OwnBase: Sendable {
    let lat, lon, askedHeightM: Double
    let base: String?
    let point: HorizonSetPoint

    init(lat: Double, lon: Double, askedHeightM: Double, base: String?, point: HorizonSetPoint) {
        self.lat = lat; self.lon = lon; self.askedHeightM = askedHeightM; self.base = base; self.point = point
    }
}

/// Every place's `OwnBase` (Android's OwnBases). An area's horizon carries candidates too, but chosen for its vantage points' eyes:
/// used for a person elsewhere in the area, they put the elevated sunrise and sunset up to about two minutes off (as the website
/// found).
///
/// Kept apart from the place's weather and terrain: one that arrives changes only the elevated times, so nothing traced through
/// the air (the visible sunrise) is done again, and a new elevation downloads nothing else.
public final class OwnBases: @unchecked Sendable {
    /// Posted on the main thread when one arrived after its place's times could have been shown without it.
    public static let didArrive = Notification.Name("ROYZmanimOwnBaseDidArrive")

    /// How many stay in memory.
    private static let maxRead = 4
    /// How many times the server is asked again for a base surface it is still building.
    private static let retries = 4
    /// After a failure, the server is asked again this much later (Android's RETRY_MS).
    private static let retryMs = 10.0 * 60 * 1000

    private struct Key { let name: String; let lat, lon, heightM: Double }

    private let env: DataEnvironment
    private let cache: RefractionCache
    private let lock = NSLock()
    private var keys: [Key]?
    /// The last ones used, the newest last; a nil base: the stored one can't be used.
    private var read: [(name: String, base: OwnBase?)] = []
    private var notBefore: [String: Double] = [:]
    private var added = 0

    init(environment: DataEnvironment, cache: RefractionCache) { env = environment; self.cache = cache }

    /// Raised whenever one is added, so that what was computed without it is computed again.
    var version: Int { lock.lock(); defer { lock.unlock() }; return added }

    /// The one kept (in memory or stored) for a place and height, computed with the same base settings as `set`; nil: none yet.
    func find(_ lat: Double, _ lon: Double, heightM: Double, set: HorizonSet) -> OwnBase? {
        lock.lock(); defer { lock.unlock() }
        // (GPS noise doesn't come this far, `PositionNoise`: the same place is asked for by the same coordinates)
        if keys == nil { keys = listKeys() }
        let name = RefractionStore.ownBaseKey(lat, lon, heightM)
        guard let k = keys?.first(where: { $0.name == name }), let own = base(k), own.base == set.terrain?["base"]?.string else { return nil }
        return own
    }

    /// A stored one, from memory when it was used lately. The lock is held.
    private func base(_ k: Key) -> OwnBase? {
        let own: OwnBase?
        if let at = read.firstIndex(where: { $0.name == k.name }) { own = read.remove(at: at).base } else { own = readStored(k) }
        keepRead(k.name, own)
        return own
    }

    private func keepRead(_ name: String, _ base: OwnBase?) {
        read.append((name, base))
        if read.count > Self.maxRead { read.removeFirst() }
    }

    /// The nearest kept for another height or place of the same area, with the same base settings: it stands in while this one's own
    /// isn't here.
    func standIn(_ lat: Double, _ lon: Double, set: HorizonSet) -> OwnBase? {
        guard let b = set.area?.bbox, b.count == 4 else { return nil }
        lock.lock(); defer { lock.unlock() }
        let settings = set.terrain?["base"]?.string
        if keys == nil { keys = listKeys() }
        let here = (keys ?? []).filter { $0.lat >= b[0] && $0.lat <= b[2] && $0.lon >= b[1] && $0.lon <= b[3] }
            .map { ($0, RefractionStore.metres($0.lat, $0.lon, lat, lon)) }.sorted { $0.1 < $1.1 }
        for (k, _) in here {
            if let own = base(k), own.base == settings { return own }
        }
        return nil
    }

    private func listKeys() -> [Key] {
        cache.allKeys().compactMap { name in
            guard let id = RefractionStore.ownBaseId(ofKey: name) else { return nil }
            let v = id.split(separator: ",").compactMap { Double($0) }
            return v.count == 3 ? Key(name: name, lat: v[0], lon: v[1], heightM: v[2]) : nil
        }
    }

    private func readStored(_ k: Key) -> OwnBase? {
        guard let h = cache.read(k.name).flatMap({ PackedHorizon.unpack($0) }), h.set.points.count == 1, let asked = h.header["asked"],
              let lat = asked["lat"]?.number, let lon = asked["lon"]?.number, let height = asked["heightM"]?.number else { return nil }
        return OwnBase(lat: lat, lon: lon, askedHeightM: height, base: h.set.terrain?["base"]?.string, point: h.set.points[0])
    }

    private func keep(_ own: OwnBase) {
        lock.lock(); defer { lock.unlock() }
        let name = RefractionStore.ownBaseKey(own.lat, own.lon, own.askedHeightM)
        let key = Key(name: name, lat: own.lat, lon: own.lon, heightM: own.askedHeightM)
        if keys == nil { keys = listKeys() }
        var drop: [Key] = []
        let others = (keys ?? []).filter { $0.name != name }
        if others.count >= RefractionStore.maxLocations {
            func savedAt(_ k: Key) -> Double { cache.read(k.name).flatMap { PackedHorizon.header($0) }?["asked"]?["savedAt"]?.number ?? 0 }
            let newest = others.map { ($0, savedAt($0)) }.sorted { $0.1 > $1.1 }.map { $0.0 }
            drop = Array(newest[(RefractionStore.maxLocations - 1)...])
        }
        for k in drop { cache.remove(k.name) }
        read.removeAll { r in r.name == name || drop.contains { $0.name == r.name } }
        keys = (keys ?? []).filter { k in k.name != name && !drop.contains { $0.name == k.name } } + [key]
        keepRead(name, own)
        added += 1
        let terrain = JSONValue.object(["base": own.base.map { .string($0) } ?? .null])
        let set = HorizonSet(mode: "base", points: [own.point], terrain: terrain)
        let point = JSONValue.object(["lat": .number(own.point.lat), "lon": .number(own.point.lon), "ground": .number(own.point.ground),
                                      "height": .number(own.point.height)])
        let asked = JSONValue.object(["lat": .number(own.lat), "lon": .number(own.lon), "heightM": .number(own.askedHeightM),
                                      "savedAt": .number(env.now())])
        let header = JSONValue.object(["mode": .string("base"), "points": .array([point]), "terrain": terrain, "asked": asked])
        if let data = PackedHorizon.pack(StoredHorizonSet(header: header, set: set)) { try? cache.write(name, data) }
    }

    /// What a first visit asks for beside the horizon, not after it: the horizon says which base settings it must be of, and it is used
    /// only where its own are the same.
    func early(_ lat: Double, _ lon: Double, heightM: Double) -> Task<HorizonSet?, Never> {
        Task { try? await ask(lat, lon, heightM, nil) }
    }

    /// Downloads the place's base for this height unless it is kept already. Never throws: the nearest vantage point's candidates
    /// stand in while it can't be had; while the server is still building it, it is asked for again in the background.
    /// `announce`: post `didArrive` when one is added (a load of the whole place tells the screens itself). `early`: see there.
    /// Returns what went wrong.
    func load(_ lat: Double, _ lon: Double, heightM: Double, set: HorizonSet, announce: Bool, early: Task<HorizonSet?, Never>? = nil,
              attempt: Int = 0) async -> String? {
        // only where the terrain has a base level at all (bare-earth terrain, a server that sends it)
        guard heightM.isFinite, find(lat, lon, heightM: heightM, set: set) == nil, set.carriesBase else { return nil }
        let base = set.terrain?["base"]?.string
        let id = "\(RefractionStore.ownBaseKey(lat, lon, heightM))|\(base ?? "")"
        if env.now() < blockedUntil(id) { return nil }
        do {
            keep(try await fetch(lat, lon, heightM, base, early: await early?.value))
            block(id, until: nil)
            if announce { DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didArrive, object: nil) } }
            return nil
        } catch {
            let wait = (error as? HorizonPendingError)?.retryAfterS
            block(id, until: env.now() + (wait.map { $0 * 1000 } ?? Self.retryMs))
            if let wait = wait, attempt < Self.retries {
                Task.detached(priority: .utility) { [self] in
                    guard (try? await env.sleep(wait + 1)) != nil else { return }
                    _ = await load(lat, lon, heightM: heightM, set: set, announce: true, attempt: attempt + 1)
                }
            }
            return "base level: \(messageOf(error))"
        }
    }

    private func blockedUntil(_ id: String) -> Double { lock.lock(); defer { lock.unlock() }; return notBefore[id] ?? 0 }
    private func block(_ id: String, until ms: Double?) { lock.lock(); notBefore[id] = ms; lock.unlock() }

    private func ask(_ lat: Double, _ lon: Double, _ heightM: Double, _ base: String?) async throws -> HorizonSet {
        let set = try await HorizonClient.fetchBase(env, lat: lat, lon: lon, heightM: heightM, version: base).decode(HorizonSet.self)
        guard !set.points.isEmpty else { throw DataError.message("no point in the answer") }
        return set
    }

    private func fetch(_ lat: Double, _ lon: Double, _ heightM: Double, _ base: String?, early: HorizonSet?) async throws -> OwnBase {
        var got: HorizonSet
        if let e = early, e.terrain?["base"]?.string == base { got = e } else { got = try await ask(lat, lon, heightM, base) }
        // land below sea level kept at 0 m (the app holds no negative heights, e.g. the Dead Sea's shore): the eye stands on that
        // land's ground, not hundreds of metres above it
        if heightM <= 0 && got.points[0].ground < 0 { got = try await ask(lat, lon, got.points[0].ground, base) }
        // the entries are directions with their candidates and no ridge
        func entries(_ list: [HorizonPoint]?) -> [HorizonPoint]? {
            list?.map { HorizonPoint(azimuthDeg: $0.azimuthDeg, distanceKm: 0, heightM: 0, baseCandidates: $0.baseCandidates) }
        }
        let p = got.points[0]
        let point = HorizonSetPoint(lat: p.lat, lon: p.lon, ground: p.ground, height: p.height, sunrise: entries(p.sunrise), sunset: entries(p.sunset))
        return OwnBase(lat: lat, lon: lon, askedHeightM: heightM, base: got.terrain?["base"]?.string, point: point)
    }
}
