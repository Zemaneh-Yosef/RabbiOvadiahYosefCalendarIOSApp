import Foundation

/// A terrain horizon as the app keeps it: the calculator's set, and the server's answer without the points' profiles
/// (its area, terrain and the like, and each point's own members).
struct StoredHorizonSet: Sendable {
    let header: JSONValue
    let set: HorizonSet

    init(header: JSONValue, set: HorizonSet) { self.header = header; self.set = set }
}

/// A terrain horizon as it is stored: the server's numbers in fixed-size integers instead of JSON text, so that a launch of the app
/// (or a widget) has them at once: a city's 10 MB of JSON takes seconds to decode. It is read in place: the directions stay in the file,
/// which the system brings in as it is read and drops when memory runs low. The Android app's PackedHorizon.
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

    /// The bytes as words.
    fileprivate struct Words {
        let bytes: UnsafeRawBufferPointer
        func callAsFunction(_ i: Int) -> Int32 { bytes.loadUnaligned(fromByteOffset: 4 * i, as: Int32.self) }
    }

    /// The three tables of integers, in the bytes themselves: `starts`, `pairs` and `entries` are the words they start at.
    fileprivate struct Tables: Sendable {
        let data: Data
        let starts: Int, pairs: Int, entries: Int

        func words<T>(_ body: (Words) -> T) -> T { data.withUnsafeBytes { body(Words(bytes: $0)) } }

        func entry(_ e: Int, _ k: Int) -> Int32 { words { $0(entries + e * PackedHorizon.entryWords + k) } }

        func point(_ e: Int) -> HorizonPoint {
            words { (word: Words) -> HorizonPoint in
                func list(_ id: Int32) -> [[Double]]? {
                    if id == none { return nil }
                    return stride(from: Int(word(starts + Int(id))), to: Int(word(starts + Int(id) + 1)), by: 2).map {
                        [value(word(pairs + $0)), value(word(pairs + $0 + 1))]
                    }
                }
                let at = entries + e * PackedHorizon.entryWords, floor = word(at + 3)
                return HorizonPoint(azimuthDeg: value(word(at)), distanceKm: value(word(at + 1)), heightM: value(word(at + 2)),
                                    alternates: list(word(at + 4)), floorM: floor == none ? nil : value(floor), baseCandidates: list(word(at + 5)))
            }
        }
    }

    /// A profile's directions, each made as it is read. `hold` copies some of them to memory, for the days that are read over and over;
    /// the rest are always there too.
    final class Directions: @unchecked Sendable {
        private struct Held { let day: Int; let tables: Tables?; let range: Range<Int> }
        private let tables: Tables
        private let from: Int
        let count: Int
        private let lock = NSLock()
        private var held: Held?

        fileprivate init(_ tables: Tables, from: Int, count: Int) { self.tables = tables; self.from = from; self.count = count }

        private var holding: Held? { lock.lock(); defer { lock.unlock() }; return held }
        /// How many of the directions are in memory (tests).
        var heldCount: Int { holding?.range.count ?? 0 }
        /// Whether `hold` was called for this day.
        func holds(_ day: Int) -> Bool { holding?.day == day }

        func point(_ i: Int) -> HorizonPoint {
            precondition(i >= 0 && i < count, "Index out of range")
            if let h = holding, let t = h.tables, h.range.contains(i) { return t.point(i - h.range.lowerBound) }
            return tables.point(from + i)
        }

        // HorizonProfile's summaries, straight from the numbers

        func azimuthDeg(_ i: Int) -> Double {
            precondition(i >= 0 && i < count, "Index out of range")
            return value(tables.entry(from + i, 0))
        }
        func hasBaseCandidates(_ i: Int) -> Bool {
            precondition(i >= 0 && i < count, "Index out of range")
            return tables.entry(from + i, 5) != none
        }

        /// Calls `take` with the word each direction starts at.
        private func forEach(_ take: (Words, Int) -> Void) {
            tables.words { (word: Words) -> Void in
                for e in from..<(from + count) { take(word, tables.entries + e * PackedHorizon.entryWords) }
            }
        }

        func lowestTerrainM() -> Double {
            var low = Double.infinity
            forEach { word, at in low = min(low, value(word(at + 2))) }
            return low
        }

        func floors() -> HorizonProfile.Floors {
            var f = HorizonProfile.Floors()
            forEach { word, at in
                let n = word(at + 3)
                if n != none { f.count += 1; f.lowestM = min(f.lowestM, value(n)) }
            }
            return f
        }

        func carriesBase() -> Bool {
            var any = false
            forEach { word, at in
                let id = word(at + 5)
                if !any, id != none { any = word(tables.starts + Int(id)) != word(tables.starts + Int(id) + 1) }
            }
            return any
        }

        /// The distance (km) and height (m) of every direction's terrain, its alternates' too.
        func forEachPlace(_ take: (Double, Double) -> Void) {
            forEach { word, at in
                take(value(word(at + 1)), value(word(at + 2)))
                let id = word(at + 4)
                if id == none { return }
                for i in stride(from: Int(word(tables.starts + Int(id))), to: Int(word(tables.starts + Int(id) + 1)), by: 2) {
                    take(value(word(tables.pairs + i)), value(word(tables.pairs + i + 1)))
                }
            }
        }

        /// Keeps the directions from one azimuth to another (degrees) in memory, and no others. `day`: what they are held for.
        func hold(day: Int, fromDeg: Double, toDeg: Double) {
            let inside = (0..<count).filter { let a = azimuthDeg($0); return a >= fromDeg && a <= toDeg }
            guard let lo = inside.first, let last = inside.last else { return keep(Held(day: day, tables: nil, range: 0..<0)) }
            var starts: [Int32] = [0], pairs: [Int32] = [], entries: [Int32] = [], ids: [Int32: Int32] = [:]
            tables.words { (word: Words) -> Void in
                func own(_ id: Int32) -> Int32 {
                    if id == none { return none }
                    if let known = ids[id] { return known }
                    for i in Int(word(tables.starts + Int(id)))..<Int(word(tables.starts + Int(id) + 1)) { pairs.append(word(tables.pairs + i)) }
                    starts.append(Int32(pairs.count))
                    ids[id] = Int32(starts.count - 2)
                    return Int32(starts.count - 2)
                }
                for i in lo...last {
                    let at = tables.entries + (from + i) * PackedHorizon.entryWords
                    for k in 0..<PackedHorizon.entryWords { entries.append(k < 4 ? word(at + k) : own(word(at + k))) }
                }
            }
            let data = (starts + pairs + entries).withUnsafeBytes { Data($0) }
            keep(Held(day: day, tables: Tables(data: data, starts: 0, pairs: starts.count, entries: starts.count + pairs.count), range: lo..<(last + 1)))
        }

        private func keep(_ h: Held) { lock.lock(); held = h; lock.unlock() }
    }

    /// The horizon packed in these bytes, its directions read in place from them; nil when they are damaged or of another version.
    static func unpack(_ data: Data) -> StoredHorizonSet? {
        guard let header = header(data), var set = try? header.decode(HorizonSet.self) else { return nil }
        /// each profile's length (nil: there is none), and where the tables are
        let read = data.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> (counts: [Int?], tables: Tables)? in
            guard let l = Layout(b), b.loadUnaligned(fromByteOffset: 8, as: UInt64.self) == checksum(UnsafeRawBufferPointer(rebasing: b[(4 * checkedFrom)...])),
                  l.profiles == 2 * set.points.count else { return nil }
            let counts: [Int?] = (0..<l.profiles).map {
                let n = b.loadUnaligned(fromByteOffset: 4 * (tablesFrom + $0), as: Int32.self)
                return n == none ? nil : Int(n)
            }
            guard counts.reduce(0, { $0 + ($1 ?? 0) }) * entryWords == l.entries else { return nil }
            let starts = tablesFrom + l.profiles
            return (counts, Tables(data: data, starts: starts, pairs: starts + l.starts, entries: starts + l.starts + l.pairs))
        }
        guard let (counts, tables) = read else { return nil }
        var from = 0
        func profile(_ i: Int) -> HorizonProfile? {
            guard let n = counts[i] else { return nil }
            defer { from += n }
            return HorizonProfile(Directions(tables, from: from, count: n))
        }
        for i in set.points.indices {
            set.points[i].sunrise = profile(2 * i)
            set.points[i].sunset = profile(2 * i + 1)
        }
        return StoredHorizonSet(header: header, set: set)
    }
}
