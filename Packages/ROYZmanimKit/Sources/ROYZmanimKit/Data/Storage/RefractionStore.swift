import Foundation

/// The site's cache layout over a RefractionCache (refraction-data.js "IndexedDB plumbing" and "Which stored place
/// serves a location"): per stored place (the last 30), each kind of data apart, plus the place index and what each
/// place's data cover, so a location is served by whichever stored place its own source would answer the same for.
final class RefractionStore: @unchecked Sendable {
    static let cacheVersion = 3
    /// The horizon data's generation on this side (sent with horizon requests, part of the stored horizon's key).
    static let terrainVersion = "bare-earth-2"
    static let maxLocations = 30

    /// `netz`: the visible sunrise's own air (`NetzAir`), kept with the horizon it is of.
    enum Kind: String, CaseIterable {
        case horizon, forecast, netz, normals, haze, sky
        /// The name its data are stored under. The air's has its version: another's is never read.
        var stored: String { self == .forecast || self == .netz ? "\(rawValue)\(airVersion)" : rawValue }
    }

    struct Spot: Equatable { let lat: Double; let lon: Double; let id: String }
    struct Places { var horizon, forecast, normals, haze, sky: Spot
        subscript(_ k: Kind) -> Spot {
            switch k { case .horizon, .netz: return horizon; case .forecast: return forecast; case .normals: return normals; case .haze: return haze; case .sky: return sky }
        }
        var all: [Spot] { [horizon, forecast, normals, haze, sky] }
        /// Names the data a location has: the same for every location they serve.
        var key: String { all.map { $0.id }.joined(separator: "|") }
    }

    /// How a write records the cell its data cover: keep what is recorded (none yet: null), or set this one.
    enum CellArg { case keep, set(JSONValue) }

    let cache: RefractionCache
    private let lock = NSLock()
    /// The places the location being loaded draws on: kept with the newest.
    var inUse: [String] = []

    init(cache: RefractionCache) {
        self.cache = cache
        sweepOldEntries()
    }

    // ── keys ──
    static func placeId(_ lat: Double, _ lon: Double) -> String { "\(String(format: "%.5f", lat)),\(String(format: "%.5f", lon))" }
    static let prefix = "refraction:v\(cacheVersion):"
    static let indexKey = "\(prefix)index"
    static let cellsKey = "\(prefix)cells"
    static func key(_ kind: Kind, _ id: String) -> String {
        kind == .horizon ? "\(prefix)\(id):horizon:\(terrainVersion)" : "\(prefix)\(id):\(kind.stored)"
    }
    static func referenceHazeKey(_ id: String) -> String { "\(prefix)reference:\(id):haze" }
    static func climateKey(_ cell: String) -> String { "\(prefix)reference:\(cell):climate" }
    static func ownBaseKey(_ lat: Double, _ lon: Double, _ heightM: Double) -> String { "\(prefix)own:\(placeId(lat, lon)),\(heightM):base" }
    /// "lat,lon,height" of a place's own base level (`OwnBases`); nil: another key.
    static func ownBaseId(ofKey key: String) -> String? {
        let start = "\(prefix)own:", end = ":base"
        return key.hasPrefix(start) && key.hasSuffix(end) ? String(key.dropFirst(start.count).dropLast(end.count)) : nil
    }
    static let currentKinds = [":base", ":\(Kind.forecast.stored)", ":\(Kind.netz.stored)", ":normals", ":haze", ":sky", ":climate", ":horizon:\(terrainVersion)"]

    static func isStaleKey(_ key: String) -> Bool {
        !key.hasPrefix(prefix) || (key != indexKey && key != cellsKey && !currentKinds.contains { key.hasSuffix($0) })
    }

    /// Drop entries an older cache or terrain version left behind.
    func sweepOldEntries() {
        for k in cache.allKeys() where k.range(of: "^refraction:v\\d+:", options: .regularExpression) != nil && Self.isStaleKey(k) {
            cache.remove(k)
        }
    }

    static func spot(_ lat: Double, _ lon: Double) -> Spot { Spot(lat: lat, lon: lon, id: placeId(lat, lon)) }

    // ── raw JSON reads / writes ──
    func readJSON(_ key: String) -> JSONValue? {
        guard let d = cache.read(key) else { return nil }
        return try? JSONValue.parse(d)
    }

    func readDecoded<T: Decodable>(_ key: String, _ t: T.Type) -> T? {
        guard let d = cache.read(key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    // ── what is kept of the storage in memory ──

    /// The horizon used last: the places it serves share it, as each copy of a city's takes tens of MB. (One: another is read again.)
    private struct KeptHorizon { let id: String; let horizon: StoredHorizonSet; var checkedAt: Double?; let jsonSize: Int? }
    private var keptHorizon: KeptHorizon?
    /// One horizon is read at a time, so that two threads don't each read their own. Taken before the other locks.
    private let horizonReading = NSLock()
    /// What the stored places cover, their areas, and the places of the location asked for last: read for every calendar that is made.
    private var keptCells: [String: JSONValue]?
    private var keptAreas: [String: JSONValue?] = [:]
    private var keptPlaces: (lat: Double, lon: Double, places: Places)?
    /// Raised by every write: what was read before one is not kept after it.
    private var writes = 0
    private let keeping = NSLock()

    private func kept<T>(_ get: () -> T?, _ set: (T) -> Void, _ read: () -> T) -> T {
        keeping.lock()
        if let v = get() { keeping.unlock(); return v }
        let before = writes
        keeping.unlock()
        let v = read()
        keeping.lock(); defer { keeping.unlock() }
        if writes == before { set(v) }
        return v
    }

    private func cells() -> [String: JSONValue] {
        kept({ keptCells }, { keptCells = $0 }) { readJSON(Self.cellsKey)?.object ?? [:] }
    }

    /// After a write; `horizon`: also of a horizon (or everything, `clearMemory`).
    private func forget(horizon: Bool) {
        keeping.lock(); defer { keeping.unlock() }
        writes += 1
        keptCells = nil
        keptPlaces = nil
        if horizon { keptHorizon = nil; keptAreas = [:] }
    }

    /// Which places are stored is read again: the app and its widget write to the same storage.
    func refresh() { forget(horizon: false) }

    /// The air and the haze used last: a place at the edge of one kind's cell has the others' from the same storage.
    private var keptForecast, keptNetz: ProviderSnapshot?
    private var keptHaze: HazeSeries?

    /// The one in memory when it is the same as `new`, which was read or downloaded for another place.
    func shared(_ new: ProviderSnapshot) -> ProviderSnapshot { share(new, \.keptForecast) }
    func sharedNetz(_ new: ProviderSnapshot) -> ProviderSnapshot { share(new, \.keptNetz) }
    func shared(_ new: HazeSeries) -> HazeSeries { share(new, \.keptHaze) }

    private func share<T: Equatable>(_ new: T, _ kept: ReferenceWritableKeyPath<RefractionStore, T?>) -> T {
        keeping.lock()
        let old = self[keyPath: kept]
        keeping.unlock()
        if let old = old, old == new { return old }
        keeping.lock(); defer { keeping.unlock() }
        self[keyPath: kept] = new
        return new
    }

    /// Nothing of the storage stays in memory (it is read again when asked for).
    func clearMemory() {
        forget(horizon: true)
        keeping.lock(); defer { keeping.unlock() }
        keptForecast = nil
        keptNetz = nil
        keptHaze = nil
    }

    // ── which stored place serves a location ──

    static func metres(_ aLat: Double, _ aLon: Double, _ lat: Double, _ lon: Double) -> Double {
        let dy = (aLat - lat) * 111_320
        let dx = ((aLon - lon + 540).truncatingRemainder(dividingBy: 360) - 180) * 111_320 * cos(lat * .pi / 180)
        return hypot(dx, dy)
    }

    private static func pair(_ v: JSONValue?) -> (Double, Double)? {
        guard let a = v?.array, a.count >= 2, let x = a[0].number, let y = a[1].number else { return nil }
        return (x, y)
    }

    /// Whether a stored place's data of one kind are what its source would give at (lat, lon): until its cell ends (`DataGrids`). Data
    /// whose source reported no cell serve only the place they were asked for. (GPS noise doesn't come this far: `PositionNoise`.)
    static func serves(_ kind: Kind, _ c: JSONValue, _ lat: Double, _ lon: Double) -> Bool {
        guard let cLat = c["lat"]?.number, let cLon = c["lon"]?.number, lat.isFinite, lon.isFinite else { return false }
        let itself = placeId(cLat, cLon) == placeId(lat, lon)
        switch kind {
        case .horizon, .netz:
            if let b = c["horizon"]?["bbox"]?.array, b.count == 4 {
                let v = b.map { $0.number ?? .nan }
                return lat >= v[0] && lat <= v[2] && lon >= v[1] && lon <= v[3]
            }
            return itself
        case .forecast:
            return itself || pair(c["forecast"]) != nil && metres(cLat, cLon, lat, lon) <= DataGrids.forecastM
        case .normals:
            guard !itself, let p = pair(c["normals"]) else { return itself }
            return DataGrids.isAveragesCentre(p.0, p.1) && DataGrids.averages(cLat, cLon) == DataGrids.averages(lat, lon)
        case .haze:
            return itself || pair(c["haze"]) != nil && DataGrids.haze(cLat, cLon) == DataGrids.haze(lat, lon)
        case .sky:
            let here = DataGrids.sky(lat, lon)
            if let s = c["sky"], let r = s["row"]?.number, let col = s["col"]?.number { return r == Double(here.row) && col == Double(here.col) }
            return DataGrids.sky(cLat, cLon) == here
        }
    }

    /// Size of an area (square degrees, longitudes scaled), for preferring the smallest.
    static func areaSize(_ area: JSONValue?) -> Double {
        let b = area?["bbox"]?.array?.map { $0.number ?? .nan }
        let k = b.map { cos(($0[0] + $0[2]) / 2 * .pi / 180) } ?? 1
        if let polys = area?["polygons"]?.array, !polys.isEmpty {
            var total = 0.0
            for rings in polys {
                for (i, rv) in (rings.array ?? []).enumerated() {
                    let r = rv.array?.map { $0.number ?? .nan } ?? []
                    var s = 0.0
                    var a = 0, j = r.count - 2
                    while a < r.count { s += r[j] * r[a + 1] - r[a] * r[j + 1]; j = a; a += 2 }
                    total += (i == 0 ? 1 : -1) * abs(s / 2)
                }
            }
            if total > 0 { return total * k }
        }
        if let b = b, b.count == 4 { return (b[2] - b[0]) * (b[3] - b[1]) * k }
        return 0
    }

    /// What is kept of a stored horizon to find it again, and when the server's terrain was last checked (`checkedAt`, epoch ms).
    static func horizonCell(_ horizon: JSONValue, checkedAt: Double?) -> JSONValue {
        let area = horizon["area"]
        var bbox: JSONValue = .null
        var outline = false
        var size = 0.0
        if let b = area?["bbox"]?.array, b.count == 4 {
            bbox = .array(b)
            outline = (area?["polygons"]?.array?.isEmpty == false)
            size = areaSize(area)
        }
        return .object(["terrain": .string(terrainVersion), "bbox": bbox, "outline": .bool(outline), "size": .number(size),
                        "checkedAt": checkedAt.map { .number($0) } ?? .null])
    }

    /// The stored place each kind of data for (lat, lon) comes from (`placesFor`).
    func placesFor(_ lat: Double, _ lon: Double) -> Places {
        kept({ keptPlaces.flatMap { $0.lat == lat && $0.lon == lon ? $0.places : nil } }, { keptPlaces = (lat, lon, $0) }) { findPlaces(lat, lon) }
    }

    private func findPlaces(_ lat: Double, _ lon: Double) -> Places {
        let raw = Self.spot(lat, lon)
        let cat = cells()
        // a fixed order (the site's Object.entries: insertion order); ids sort the same as they were written
        let entries = cat.sorted { $0.key < $1.key }
        func hits(_ kind: Kind) -> [(String, JSONValue)] {
            entries.filter { id, c in
                guard let v = c[kind.rawValue] else { return false }
                if kind == .horizon && v["terrain"]?.string != Self.terrainVersion { return false }
                return Self.serves(kind, c, lat, lon)
            }
        }
        func toSpot(_ e: (String, JSONValue)?) -> Spot {
            guard let e = e, let la = e.1["lat"]?.number, let lo = e.1["lon"]?.number else { return raw }
            return Spot(lat: la, lon: lo, id: e.0)
        }
        func dist(_ c: JSONValue) -> Double { Self.metres(c["lat"]?.number ?? .nan, c["lon"]?.number ?? .nan, lat, lon) }
        func nearest(_ kind: Kind) -> Spot {
            toSpot(hits(kind).enumerated().sorted { a, b in
                let da = dist(a.element.1), db = dist(b.element.1)
                return da < db || (da == db && a.offset < b.offset)
            }.first?.element)
        }
        let h = hits(.horizon)
        let inAreas = h.filter { $0.1["horizon"]?["bbox"]?.array != nil }.enumerated().sorted { a, b in
            let sa = a.element.1["horizon"]?["size"]?.number ?? 0, sb = b.element.1["horizon"]?["size"]?.number ?? 0
            return sa < sb || (sa == sb && a.offset < b.offset)
        }.map { $0.element }
        var horizon = raw
        let area = inAreas.first { id, c in
            guard c["horizon"]?["outline"]?.bool == true else { return true }
            guard let a = storedArea(id), a.truthy else { return true }
            return HorizonClient.areaContains(a, lat: lat, lon: lon)
        }
        if let area = area { horizon = toSpot(area) } else {
            horizon = toSpot(h.filter { $0.1["horizon"]?["bbox"]?.array == nil }.enumerated().sorted { a, b in
                let da = dist(a.element.1), db = dist(b.element.1)
                return da < db || (da == db && a.offset < b.offset)
            }.first?.element)
        }
        return Places(horizon: horizon, forecast: nearest(.forecast), normals: nearest(.normals), haze: nearest(.haze), sky: nearest(.sky))
    }

    // ── the stored horizon ──

    /// As older versions of the app stored it, and one that can't be packed (`PackedHorizon`).
    private enum AsJSON { static let horizon = "horizon", checkedAt = "terrainCheckedAt" }

    struct ReadHorizon {
        var horizon: StoredHorizonSet
        var checkedAt: Double?
        /// The size of the JSON it was read from; nil when it was packed.
        var jsonSize: Int?
    }

    /// A place's stored horizon, not yet checked for a location. The one in memory when it is the one used last.
    func readHorizon(_ id: String) -> ReadHorizon? {
        horizonReading.lock(); defer { horizonReading.unlock() }
        keeping.lock()
        let mine = keptHorizon.flatMap { $0.id == id ? $0 : nil }, before = writes
        keeping.unlock()
        // (checked at another time: the widget or the app stored it since)
        if let k = mine, k.checkedAt == cells()[id]?["horizon"]?["checkedAt"]?.number {
            return ReadHorizon(horizon: k.horizon, checkedAt: k.checkedAt, jsonSize: k.jsonSize)
        }
        // let go of before another is read: a calendar still shown has its own hold on it
        keeping.lock(); keptHorizon = nil; keeping.unlock()
        guard let read = readStoredHorizon(id) else { return nil }
        keeping.lock(); defer { keeping.unlock() }
        if writes == before { keptHorizon = KeptHorizon(id: id, horizon: read.horizon, checkedAt: read.checkedAt, jsonSize: read.jsonSize) }
        return read
    }

    private func readStoredHorizon(_ id: String) -> ReadHorizon? {
        guard let d = cache.readInPlace(Self.key(.horizon, id)) else { return nil }
        let checkedAt = cells()[id]?["horizon"]?["checkedAt"]?.number
        if PackedHorizon.isPacked(d) { return PackedHorizon.unpack(d).map { ReadHorizon(horizon: $0, checkedAt: checkedAt, jsonSize: nil) } }
        guard let h = HorizonReader.read(d, member: AsJSON.horizon) else { return nil }
        return ReadHorizon(horizon: h, checkedAt: [checkedAt, HorizonReader.number(d, member: AsJSON.checkedAt)].compactMap { $0 }.max(), jsonSize: d.count)
    }

    private func storedArea(_ id: String) -> JSONValue? {
        kept({ keptAreas[id] }, { keptAreas[id] = .some($0) }) { () -> JSONValue? in
            guard let d = cache.readInPlace(Self.key(.horizon, id)) else { return nil }
            return (PackedHorizon.isPacked(d) ? PackedHorizon.header(d) : HorizonReader.header(d, member: AsJSON.horizon))?["area"]
        }
    }

    /// Stores a horizon the server sent (`answer`). Returns it as it is read in place from the storage (or `h`, when it can't be).
    @discardableResult
    func writeHorizon(_ place: Spot, _ h: StoredHorizonSet, answer: Data, checkedAt: Double?) -> StoredHorizonSet {
        let packed = PackedHorizon.pack(h)
        let data = packed
            ?? Data("{\"\(AsJSON.horizon)\":".utf8) + answer + Data(",\"\(AsJSON.checkedAt)\":\(checkedAt.map { "\($0)" } ?? "null")}".utf8)
        writeForPlace(place, .horizon, data, cell: .set(Self.horizonCell(h.header, checkedAt: checkedAt)))
        // (not another one, still there when this one couldn't be written)
        guard packed != nil, cache.readInPlace(Self.key(.horizon, place.id)) == data else { return h }
        return readHorizon(place.id)?.horizon ?? h
    }

    /// Packs a horizon an older version of the app stored as JSON, once (unless another was stored meanwhile). Returns it as it is read
    /// from then on; nil: it isn't packed.
    @discardableResult
    func packHorizon(_ id: String, _ read: ReadHorizon) -> ReadHorizon? {
        guard let size = read.jsonSize, let packed = PackedHorizon.pack(read.horizon), replace(id, packed, size: size, checkedAt: read.checkedAt) else { return nil }
        return readHorizon(id).flatMap { $0.jsonSize == nil ? $0 : nil }
    }

    private func replace(_ id: String, _ packed: Data, size: Int, checkedAt: Double?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let now = cache.readInPlace(Self.key(.horizon, id)), now.count == size, !PackedHorizon.isPacked(now) else { return false }
        // the time first: were it lost, the terrain would only be checked again
        setCheckedAt(id, checkedAt)
        guard (try? cache.write(Self.key(.horizon, id), packed)) != nil else { return false }
        forget(horizon: true)
        return true
    }

    /// The stored horizon is still the server's (checked daily: only this small entry is written for it).
    func horizonChecked(_ id: String, at ms: Double) {
        lock.lock(); defer { lock.unlock() }
        setCheckedAt(id, ms)
        keeping.lock(); defer { keeping.unlock() }
        if keptHorizon?.id == id { keptHorizon?.checkedAt = ms }
    }

    private func setCheckedAt(_ id: String, _ ms: Double?) {
        guard let ms = ms, var cells = readJSON(Self.cellsKey)?.object, var mine = cells[id]?.object, var h = mine["horizon"]?.object else { return }
        h["checkedAt"] = .number(ms)
        mine["horizon"] = .object(h)
        cells[id] = .object(mine)
        try? cache.write(Self.cellsKey, JSONValue.object(cells).data())
        forget(horizon: false)
    }

    // ── writes ──

    /// Write one kind of a place's data and what it covers, keeping only the last maxLocations places. `unless`: what is stored now is
    /// better than `value` (looked at while nothing else can write).
    func writeForPlace(_ place: Spot, _ kind: Kind, _ value: Data, cell: CellArg, unless: ((Data) -> Bool)? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let better = unless, let now = cache.read(Self.key(kind, place.id)), better(now) { return }
        let id = place.id
        let old = readJSON(Self.indexKey)?.array?.compactMap { $0.string } ?? []
        let using = inUse.filter { $0 != id && old.contains($0) }
        var index = [id] + using + old.filter { $0 != id && !using.contains($0) }
        var cells = readJSON(Self.cellsKey)?.object ?? [:]
        if index.count > Self.maxLocations {
            for evicted in index[Self.maxLocations...] {
                for k in Kind.allCases { cache.remove(Self.key(k, evicted)) }
                cells[evicted] = nil
            }
            index = Array(index.prefix(Self.maxLocations))
        }
        var mine = cells[id]?.object ?? ["lat": .number(place.lat), "lon": .number(place.lon)]
        // (the visible sunrise's air is found with its horizon)
        if kind != .netz { switch cell {
        case .set(let c): mine[kind.rawValue] = c
        case .keep: if mine[kind.rawValue] == nil { mine[kind.rawValue] = .null }
        } }
        cells[id] = .object(mine)
        do {
            try cache.write(Self.key(kind, id), value)
            try cache.write(Self.indexKey, JSONValue.array(index.map { .string($0) }).data())
            try cache.write(Self.cellsKey, JSONValue.object(cells).data())
        } catch { /* best-effort: the data is used for this load anyway */ }
        forget(horizon: kind == .horizon)
    }

    /// A reference place's entry (outside the place index).
    func writeReference(_ key: String, _ value: Data) {
        lock.lock(); defer { lock.unlock() }
        try? cache.write(key, value)
    }
}

