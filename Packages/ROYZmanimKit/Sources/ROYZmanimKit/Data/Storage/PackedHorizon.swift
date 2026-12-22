import Foundation

/// A terrain horizon as the app keeps it: the calculator's set, and the server's answer without the points' profiles
/// (its area, terrain and the like, and each point's own members).
struct StoredHorizonSet: Sendable {
    let header: JSONValue
    let set: HorizonSet

    init(header: JSONValue, set: HorizonSet) { self.header = header; self.set = set }

    /// From the server's answer (or a copy of it stored as JSON); nil when it isn't a horizon.
    init?(answer: JSONValue) {
        guard answer.object != nil, let set = try? answer.decode(HorizonSet.self) else { return nil }
        self.init(header: Self.header(of: answer), set: set)
    }

    static func header(of answer: JSONValue) -> JSONValue {
        guard var o = answer.object, let points = o["points"]?.array else { return answer }
        o["points"] = .array(points.map { p in
            guard var q = p.object else { return p }
            q["sunrise"] = nil; q["sunset"] = nil
            return .object(q)
        })
        return .object(o)
    }
}

/// A terrain horizon as it is stored: the server's numbers in fixed-size integers instead of JSON text, so that a launch of the app
/// (or a widget) has them at once: a city's 10 MB of JSON takes seconds to decode. The Android app's PackedHorizon.
///
/// Nothing is rounded: the server sends its numbers with at most three decimals, so each is a whole number of thousandths, and a set
/// with a number that isn't is not packed (`pack` returns nil; it is then stored as JSON). Equal lists of candidates, which
/// neighbouring directions often share, are written once.
///
/// 32-bit little-endian words (every device's own order): `magic`, `version`, two of checksum over all after them, the sizes, then
/// tables of integers: each profile's length, where each list starts, the lists' pairs, the profiles' entries; last the header (JSON).
enum PackedHorizon {
    private static let magic: Int32 = 0x4e5a_485a // "ZHZN"
    /// Raise when the layout changes: data of another version are not read (the horizon is downloaded again).
    private static let version: Int32 = 1
    /// Magic, version, checksum (two words).
    private static let checkedFrom = 4
    /// Header bytes, profiles, list starts, pair numbers, entry numbers.
    private static let sizeWords = 5
    private static let tablesFrom = checkedFrom + sizeWords
    /// Steps per unit: the server's numbers have at most three decimals.
    private static let scale = 1000.0
    private static let none = Int32.min
    /// -0.0, which no whole number stands for.
    private static let minusZero = Int32.min + 1
    private static let entryWords = 6

    private struct NotExact: Error {}

    private static func step(_ v: Double) throws -> Int32 {
        if v == 0 { return v.sign == .minus ? minusZero : 0 }
        let n = (v * scale).rounded()
        guard n > Double(minusZero), n <= Double(Int32.max), n / scale == v else { throw NotExact() }
        return Int32(n)
    }

    private static func value(_ n: Int32) -> Double { n == minusZero ? -0.0 : Double(n) / scale }

    static func isPacked(_ data: Data) -> Bool {
        withUnsafeBytes(of: magic) { data.starts(with: $0) }
    }

    /// The bytes to store, or nil when the set has a number (or a measured point) this format can't hold exactly.
    static func pack(_ h: StoredHorizonSet) -> Data? {
        do {
            var profiles: [Int32] = [], starts: [Int32] = [0], pairs: [Int32] = [], entries: [Int32] = []
            var ids: [[Int32]: Int32] = [:]
            func listId(_ list: [[Double]]?) throws -> Int32 {
                guard let list = list else { return none }
                var steps: [Int32] = []
                steps.reserveCapacity(list.count * 2)
                for p in list {
                    guard p.count == 2 else { throw NotExact() }
                    steps.append(try step(p[0])); steps.append(try step(p[1]))
                }
                if let id = ids[steps] { return id }
                pairs.append(contentsOf: steps)
                starts.append(Int32(pairs.count))
                let id = Int32(starts.count - 2)
                ids[steps] = id
                return id
            }
            for p in h.set.points {
                for profile in [p.sunrise, p.sunset] {
                    guard let profile = profile else { profiles.append(none); continue }
                    profiles.append(Int32(profile.count))
                    for q in profile {
                        guard let km = q.distanceKm, let m = q.heightM, q.elevationDeg == nil else { throw NotExact() }
                        entries.append(try step(q.azimuthDeg)); entries.append(try step(km)); entries.append(try step(m))
                        entries.append(try q.floorM.map(step) ?? none)
                        entries.append(try listId(q.alternates)); entries.append(try listId(q.baseCandidates))
                    }
                }
            }
            let header = h.header.data()
            let sizes = [header.count, profiles.count, starts.count, pairs.count, entries.count].map { Int32($0) }
            var body = Data(capacity: 4 * (sizeWords + profiles.count + starts.count + pairs.count + entries.count) + header.count)
            for table in [sizes, profiles, starts, pairs, entries] { table.withUnsafeBytes { body.append(contentsOf: $0) } }
            body.append(header)
            var out = Data(capacity: 4 * checkedFrom + body.count)
            for w in [magic, version] { withUnsafeBytes(of: w) { out.append(contentsOf: $0) } }
            withUnsafeBytes(of: body.withUnsafeBytes { checksum($0) }) { out.append(contentsOf: $0) }
            out.append(body)
            return out
        } catch { return nil }
    }

    /// FNV-1a over 8 bytes at a time: every step can be undone, so data with any one word changed never pass.
    private static func checksum(_ b: UnsafeRawBufferPointer) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325 ^ UInt64(b.count)
        var i = 0
        while i + 8 <= b.count { h = (h ^ b.loadUnaligned(fromByteOffset: i, as: UInt64.self)) &* 0x100_0000_01b3; i += 8 }
        while i < b.count { h = (h ^ UInt64(b[i])) &* 0x100_0000_01b3; i += 1 }
        return h
    }

    /// Where the tables and the header are, once the magic, version and sizes fit the data.
    private struct Layout {
        var header = 0, profiles = 0, starts = 0, pairs = 0, entries = 0
        var headerFrom: Int { 4 * (tablesFrom + profiles + starts + pairs + entries) }

        init?(_ b: UnsafeRawBufferPointer) {
            guard b.count >= 4 * tablesFrom, b.loadUnaligned(as: Int32.self) == magic,
                  b.loadUnaligned(fromByteOffset: 4, as: Int32.self) == version else { return nil }
            let s = (0..<sizeWords).map { Int(b.loadUnaligned(fromByteOffset: 4 * (checkedFrom + $0), as: Int32.self)) }
            guard s.allSatisfy({ $0 >= 0 }) else { return nil }
            header = s[0]; profiles = s[1]; starts = s[2]; pairs = s[3]; entries = s[4]
            guard headerFrom + header == b.count else { return nil }
        }
    }

    /// Only the header (the area, to see which stored place a location belongs to).
    static func header(_ data: Data) -> JSONValue? {
        let part: Data? = data.withUnsafeBytes { b in Layout(b).map { Data(b[$0.headerFrom...]) } }
        return part.flatMap { try? JSONValue.parse($0) }
    }

    /// The horizon packed in these bytes; nil when they are damaged or of another version.
    static func unpack(_ data: Data) -> StoredHorizonSet? {
        guard let header = header(data), var set = try? header.decode(HorizonSet.self) else { return nil }
        let good: Bool = data.withUnsafeBytes { b in
            guard let l = Layout(b), b.loadUnaligned(fromByteOffset: 8, as: UInt64.self) == checksum(UnsafeRawBufferPointer(rebasing: b[(4 * checkedFrom)...])),
                  l.profiles == 2 * set.points.count else { return false }
            func word(_ i: Int) -> Int32 { b.loadUnaligned(fromByteOffset: 4 * i, as: Int32.self) }
            let startsFrom = tablesFrom + l.profiles, pairsFrom = startsFrom + l.starts, entriesFrom = pairsFrom + l.pairs
            let lists: [[[Double]]] = (0..<max(0, l.starts - 1)).map { id in
                stride(from: Int(word(startsFrom + id)), to: Int(word(startsFrom + id + 1)), by: 2).map { [value(word(pairsFrom + $0)), value(word(pairsFrom + $0 + 1))] }
            }
            var e = entriesFrom
            func profile(_ i: Int) -> [HorizonPoint]? {
                let n = word(tablesFrom + i)
                if n == none { return nil }
                var list: [HorizonPoint] = []
                list.reserveCapacity(Int(n))
                for _ in 0..<n {
                    let floor = word(e + 3), alternates = word(e + 4), base = word(e + 5)
                    list.append(HorizonPoint(azimuthDeg: value(word(e)), distanceKm: value(word(e + 1)), heightM: value(word(e + 2)),
                                             alternates: alternates == none ? nil : lists[Int(alternates)], floorM: floor == none ? nil : value(floor),
                                             baseCandidates: base == none ? nil : lists[Int(base)]))
                    e += entryWords
                }
                return list
            }
            for i in set.points.indices {
                set.points[i].sunrise = profile(2 * i)
                set.points[i].sunset = profile(2 * i + 1)
            }
            return true
        }
        return good ? StoredHorizonSet(header: header, set: set) : nil
    }
}
