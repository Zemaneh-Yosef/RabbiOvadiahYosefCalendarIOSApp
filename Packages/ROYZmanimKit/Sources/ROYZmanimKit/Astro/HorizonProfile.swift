import Foundation

/// The horizon from one vantage point: its directions, each made as it is read. Those of a stored horizon stay in its file
/// (`PackedHorizon.Directions`; as points a city's took tens of MB), any others are kept as points. Copies share one storage, and are
/// equal when their directions are.
///
/// What every calculation needs of all the directions is worked out once, from the numbers as they are: reading them all each time takes
/// longer than tracing the few the Sun crosses (the Android app's HorizonProfile).
public struct HorizonProfile: RandomAccessCollection, Hashable, Codable, Sendable, ExpressibleByArrayLiteral {
    enum Source {
        case points([HorizonPoint])
        case stored(PackedHorizon.Directions)
    }

    /// How many directions have a floor, and the lowest of these (infinity: none).
    struct Floors { var count = 0; var lowestM = Double.infinity }
    /// The directions by azimuth (equal azimuths keep the profile's order), and those azimuths, in [0, 360).
    struct ByAzimuth { let order: [Int]; let azimuthDeg: [Double] }
    /// From an eye at `eyeM`: the highest of it and the terrain (m), the farthest terrain (m), and the steepest straight line to any.
    struct Extent { let eyeM: Double; var topM: Double; var farM = 1.0; var steepest = 0.0 }

    private final class Storage: @unchecked Sendable {
        let source: Source
        let lock = NSLock()
        var lowestTerrainM: Double?
        var floors: Floors?
        var byAzimuth: ByAzimuth?
        var extent: Extent?
        var hasBase: Bool?
        init(_ source: Source) { self.source = source }
    }
    private let storage: Storage

    public init(_ points: [HorizonPoint]) { storage = Storage(.points(points)) }
    public init(arrayLiteral points: HorizonPoint...) { self.init(points) }
    init(_ stored: PackedHorizon.Directions) { storage = Storage(.stored(stored)) }

    // ── the directions ──

    public var startIndex: Int { 0 }
    public var endIndex: Int {
        switch storage.source {
        case .points(let p): return p.count
        case .stored(let d): return d.count
        }
    }
    public subscript(_ i: Int) -> HorizonPoint {
        switch storage.source {
        case .points(let p): return p[i]
        case .stored(let d): return d.point(i)
        }
    }

    /// `self[i].azimuthDeg`, without making the point.
    func azimuthDeg(at i: Int) -> Double {
        switch storage.source {
        case .points(let p): return p[i].azimuthDeg
        case .stored(let d): return d.azimuthDeg(i)
        }
    }

    /// Whether `self[i].baseCandidates` isn't nil.
    func hasBaseCandidates(at i: Int) -> Bool {
        switch storage.source {
        case .points(let p): return p[i].baseCandidates != nil
        case .stored(let d): return d.hasBaseCandidates(i)
        }
    }

    /// The directions read in place from a stored horizon; nil: they are all in memory.
    var stored: PackedHorizon.Directions? {
        if case .stored(let d) = storage.source { return d }
        return nil
    }

    // ── what is worked out of all of them, once ──

    private func once<T>(_ kept: ReferenceWritableKeyPath<Storage, T?>, _ make: () -> T) -> T {
        storage.lock.lock(); defer { storage.lock.unlock() }
        if let v = storage[keyPath: kept] { return v }
        let v = make()
        storage[keyPath: kept] = v
        return v
    }

    /// The lowest terrain, m above sea level; infinity: none.
    var lowestTerrainM: Double {
        once(\.lowestTerrainM) {
            switch storage.source {
            case .points(let p): return p.reduce(.infinity) { low, q in q.heightM.map { $0.isFinite ? Swift.min(low, $0) : low } ?? low }
            case .stored(let d): return d.lowestTerrainM()
            }
        }
    }

    var floors: Floors {
        once(\.floors) {
            switch storage.source {
            case .points(let p):
                return p.reduce(into: Floors()) { f, q in
                    if let m = q.floorM, m.isFinite { f.count += 1; f.lowestM = Swift.min(f.lowestM, m) }
                }
            case .stored(let d): return d.floors()
            }
        }
    }

    var byAzimuth: ByAzimuth {
        once(\.byAzimuth) {
            let az = indices.map { (azimuthDeg(at: $0).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) }
            // as the server's mostly are
            if zip(az, az.dropFirst()).allSatisfy({ $0 <= $1 }) { return ByAzimuth(order: Array(az.indices), azimuthDeg: az) }
            let order = az.indices.sorted { x, y in az[x] != az[y] ? az[x] < az[y] : x < y }
            return ByAzimuth(order: order, azimuthDeg: order.map { az[$0] })
        }
    }

    /// Kept for the last eye asked for: a profile is of one vantage point.
    func extent(eyeM: Double) -> Extent {
        storage.lock.lock(); defer { storage.lock.unlock() }
        if let e = storage.extent, e.eyeM == eyeM { return e }
        var e = Extent(eyeM: eyeM, topM: eyeM)
        func take(_ km: Double, _ m: Double) {
            e.topM = Swift.max(e.topM, m); e.farM = Swift.max(e.farM, km * 1000); e.steepest = Swift.max(e.steepest, abs(m - eyeM) / (km * 1000))
        }
        switch storage.source {
        case .points(let points):
            for p in points where p.elevationDeg == nil {
                take(p.distanceKm ?? .nan, p.heightM ?? .nan)
                for alt in p.alternates ?? [] where alt.count >= 2 { take(alt[0], alt[1]) }
            }
        case .stored(let d): d.forEachPlace(take)
        }
        storage.extent = e
        return e
    }

    /// Whether any direction has candidates for the base level.
    var carriesBase: Bool {
        once(\.hasBase) {
            switch storage.source {
            case .points(let p): return p.contains { !($0.baseCandidates ?? []).isEmpty }
            case .stored(let d): return d.carriesBase()
            }
        }
    }

    // ── equal by the directions ──

    public static func == (a: HorizonProfile, b: HorizonProfile) -> Bool {
        a.storage === b.storage || (a.count == b.count && a.elementsEqual(b))
    }

    public func hash(into h: inout Hasher) {
        h.combine(count)
        if count > 0 { h.combine(azimuthDeg(at: 0)); h.combine(self[count / 2]) }
    }

    public init(from decoder: Decoder) throws { self.init(try decoder.singleValueContainer().decode([HorizonPoint].self)) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(Array(self))
    }
}

extension HorizonSet {
    /// Yesterday (still today somewhere in the place's day), today and the week ahead.
    static let heldDays = 8
    private static let heldMarginDeg = 3.0

    /// Keeps the directions the Sun rises in at this latitude in the week from `from` in memory, when the set is read in place from its
    /// file. Only for speed: the other directions are read from the file, so what is held changes no time.
    func holdWeek(from: PlainDate, latitude: Double) {
        let day = from.epochDay
        guard points.contains(where: { $0.sunrise?.stored.map { !$0.holds(day) } ?? false }) else { return }
        var lo = Double.infinity, hi = -Double.infinity
        for i in 0...Self.heldDays {
            // the declination to half a degree, and the Sun's azimuth from just below the horizon to where it stands over most ridges
            let d = from.adding(days: i), dayOfYear = d.epochDay - PlainDate(year: d.year, month: 1, day: 1).epochDay + 1
            let dec = -23.44 * cos(2 * Double.pi * Double(dayOfYear + 10) / 365) * Double.pi / 180, lat = latitude * Double.pi / 180
            for altDeg in [-1.0, 5.0] {
                let alt = altDeg * Double.pi / 180
                let az = acos((sin(dec) - sin(lat) * sin(alt)) / (cos(lat) * cos(alt))) * 180 / Double.pi
                if az.isNaN { continue } // it doesn't rise (or set) then
                lo = min(lo, az); hi = max(hi, az)
            }
        }
        for p in points { p.sunrise?.stored?.hold(day: day, fromDeg: lo - Self.heldMarginDeg, toDeg: hi + Self.heldMarginDeg) }
    }
}
