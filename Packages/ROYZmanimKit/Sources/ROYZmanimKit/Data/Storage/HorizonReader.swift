import Foundation

/// Reads a horizon's JSON in one pass, without a tree of all of it: a city's is 10 MB, nearly all of it the points' profiles, and as
/// `JSONValue` that took about 200 MB for a moment, more than a widget may use (the Android app's HorizonClient.read).
///
/// Only the profiles are read here, as they are met; the rest (a few KB) is copied out as JSON and decoded as any other. A profile
/// written in a way this doesn't expect is decoded by JSONDecoder, so what is accepted, and every number, is the same.
///
/// The server's packed form (`packed: 1`, its horizon_pack.py) has the profiles as `columns` instead: each holds one field as whole
/// numbers, each the difference from the one before in its profile. It is read into the same set.
struct HorizonReader {
    /// The answer without the profiles, as JSON.
    private var header = Data()
    /// Each point's sunrise and sunset.
    private var profiles: [(sunrise: [HorizonPoint]?, sunset: [HorizonPoint]?)] = []
    /// Equal lists of candidates, which neighbouring directions often share, are kept once (as `PackedHorizon`).
    private var lists: [[Double]: [[Double]]] = [:]
    /// The packed form's columns, by name; nil: the answer isn't packed.
    private var columns: [String: [Int]]?
    private var isPacked = false

    private struct Unexpected: Error {}

    /// The horizon in `json`: the server's answer, or with `member` the value of that member of an object. nil when it isn't one.
    static func read(_ json: Data, member: String? = nil) -> StoredHorizonSet? {
        guard var r = parse(json, member: member, keepsProfiles: true), var header = try? JSONValue.parse(r.header),
              var set = try? header.decode(HorizonSet.self), set.points.count == r.profiles.count else { return nil }
        if r.isPacked {
            guard r.unpackColumns() else { return nil }
            if set.hasBase == true, r.columns?["sunrise.baseCandidates.count"] == nil, var o = header.object {
                set.baseLeftOut = true
                o["baseLeftOut"] = .bool(true)
                header = .object(o)
            }
        }
        for i in set.points.indices {
            set.points[i].sunrise = r.profiles[i].sunrise.map { HorizonProfile($0) }
            set.points[i].sunset = r.profiles[i].sunset.map { HorizonProfile($0) }
        }
        return StoredHorizonSet(header: header, set: set)
    }

    /// Everything but the profiles, which are passed over.
    static func header(_ json: Data, member: String? = nil) -> JSONValue? {
        parse(json, member: member, keepsProfiles: false).flatMap { try? JSONValue.parse($0.header) }
    }

    /// A number that is a member of an object.
    static func number(_ json: Data, member: String) -> Double? {
        json.withUnsafeBytes { b in
            var s = Scanner(b)
            guard let v = try? s.member(member) else { return nil }
            return (try? JSONValue.parse(Data(b[v])))?.number
        }
    }

    private static func parse(_ json: Data, member: String?, keepsProfiles: Bool) -> HorizonReader? {
        json.withUnsafeBytes { b in
            var r = HorizonReader(), s = Scanner(b)
            do {
                if let member {
                    guard let v = try s.member(member) else { return nil }
                    s.at = v.lowerBound
                }
                try r.readAnswer(&s, keepsProfiles)
                if member == nil { try s.end() }
                return r
            } catch { return nil }
        }
    }

    private mutating func readAnswer(_ s: inout Scanner, _ keepsProfiles: Bool) throws {
        try copyObject(&s) { r, s, key in
            if key == "packed" {
                guard try s.number() == 1 else { throw Unexpected() } // another form
                r.isPacked = true
                return true
            }
            if key == "columns" {
                if keepsProfiles { r.columns = try Self.columns(&s) } else { _ = try s.skip() }
                return true
            }
            guard key == "points", s.next == UInt8(ascii: "[") else { return false }
            r.header.append(contentsOf: Data("\"points\":[".utf8))
            var first = true
            try s.array { s in
                if !first { r.header.append(UInt8(ascii: ",")) }
                first = false
                var point: (sunrise: [HorizonPoint]?, sunset: [HorizonPoint]?) = (nil, nil)
                try r.copyObject(&s) { r, s, key in
                    guard key == "sunrise" || key == "sunset" else { return false }
                    var profile: [HorizonPoint]?
                    if keepsProfiles { profile = try r.profile(&s) } else { _ = try s.skip() }
                    if key == "sunrise" { point.sunrise = profile } else { point.sunset = profile }
                    return true
                }
                r.profiles.append(point)
            }
            r.header.append(UInt8(ascii: "]"))
            return true
        }
    }

    /// Copies an object to `header`, but for the members `take` reads itself (it returns true; it may write them).
    private mutating func copyObject(_ s: inout Scanner, _ take: (inout HorizonReader, inout Scanner, String?) throws -> Bool) throws {
        header.append(UInt8(ascii: "{"))
        var written = false
        try s.object { s, key in
            let before = header.count
            if written { header.append(UInt8(ascii: ",")) }
            let start = header.count
            if try take(&self, &s, s.plain(key)) {
                if header.count > start { written = true } else { header.removeLast(header.count - before) }
                return
            }
            header.append(contentsOf: s.bytes[key])
            header.append(UInt8(ascii: ":"))
            header.append(contentsOf: s.bytes[try s.skip()])
            written = true
        }
        header.append(UInt8(ascii: "}"))
    }

    // ── the packed form ──

    private static func columns(_ s: inout Scanner) throws -> [String: [Int]] {
        var out: [String: [Int]] = [:]
        try s.object { s, key in
            guard let name = s.plain(key) else { throw Unexpected() }
            var list: [Int] = []
            try s.array { s in
                let v = try s.number()
                guard let n = Int(exactly: v) else { throw Unexpected() }
                list.append(n)
            }
            out[name] = list
        }
        return out
    }

    /// The points' profiles from the columns: all the points' sunrises, then all their sunsets. False when they don't fit together.
    private mutating func unpackColumns() -> Bool {
        guard let columns, let counts = columns["count"], counts.count == 2 * profiles.count else { return false }
        var profile = 0
        for event in SolarEvent.allCases {
            func column(_ name: String) -> [Int]? { columns["\(event.rawValue).\(name)"] }
            guard let az = column("azimuth"), let km = column("distance"), let m = column("height"), let has = column("hasFloor"), let floors = column("floor"),
                  km.count == az.count, m.count == az.count, has.count == az.count else { return false }
            struct Pairs { let count: [Int], km: [Int], m: [Int]; var at = 0 }
            func pairs(_ key: String) -> Pairs? {
                guard let count = column("\(key).count"), let km = column("\(key).distance"), let m = column("\(key).height") else { return nil }
                return Pairs(count: count, km: km, m: m)
            }
            var alternates = pairs("alternates"), base = pairs("baseCandidates")
            if let a = alternates, a.count.count != az.count { return false }
            if let b = base, b.count.count != az.count { return false }
            var i = 0, f = 0
            /// The list of the direction `i` (0: it has none; else the number of pairs + 1); false when the columns end early.
            func list(_ c: inout Pairs?, _ to: inout [[Double]]?) -> Bool {
                guard var p = c, p.count[i] > 0 else { return (c?.count[i] ?? 0) >= 0 }
                let n = p.count[i] - 1
                guard p.at + n <= p.km.count, p.at + n <= p.m.count else { return false }
                var numbers: [Double] = [], x = 0, y = 0
                numbers.reserveCapacity(2 * n)
                for g in p.at..<(p.at + n) {
                    x += p.km[g]; y += p.m[g]
                    numbers.append(Double(x) / 1000); numbers.append(Double(y) / 10)
                }
                p.at += n
                c = p
                to = shared(numbers)
                return true
            }
            for k in profiles.indices {
                let n = counts[profile]
                profile += 1
                guard n >= 0, i + n <= az.count else { return false }
                var entries: [HorizonPoint] = []
                entries.reserveCapacity(n)
                var a = 0, d = 0, h = 0, floor = 0
                for _ in 0..<n {
                    a += az[i]; d += km[i]; h += m[i]
                    var e = HorizonPoint(azimuthDeg: Double(a) / 100, distanceKm: Double(d) / 1000, heightM: Double(h) / 10)
                    if has[i] != 0 {
                        guard f < floors.count else { return false }
                        floor += floors[f]; f += 1
                        e.floorM = Double(floor) / 10
                    }
                    guard list(&alternates, &e.alternates), list(&base, &e.baseCandidates) else { return false }
                    entries.append(e)
                    i += 1
                }
                if event == .sunrise { profiles[k].sunrise = entries } else { profiles[k].sunset = entries }
            }
            if i != az.count { return false }
        }
        return true
    }

    // ── a profile ──

    private mutating func profile(_ s: inout Scanner) throws -> [HorizonPoint]? {
        let from = s.at
        do {
            guard s.next == UInt8(ascii: "[") else { throw Unexpected() }
            var points: [HorizonPoint] = []
            try s.array { points.append(try entry(&$0)) }
            return points
        } catch {
            s.at = from
            let value = Data(s.bytes[try s.skip()])
            return try JSONDecoder().decode([HorizonPoint]?.self, from: value)
        }
    }

    private mutating func entry(_ s: inout Scanner) throws -> HorizonPoint {
        var azimuth: Double?, p = HorizonPoint(azimuthDeg: 0)
        try s.object { s, key in
            switch s.plain(key) {
            case "azimuthDeg": azimuth = try s.number()
            case "distanceKm": p.distanceKm = try s.number()
            case "heightM": p.heightM = try s.number()
            case "floorM": p.floorM = try s.number()
            case "elevationDeg": p.elevationDeg = try s.number()
            case "alternates": p.alternates = try pairs(&s)
            case "baseCandidates": p.baseCandidates = try pairs(&s)
            case nil: throw Unexpected()
            default: _ = try s.skip()
            }
        }
        guard let azimuth else { throw Unexpected() }
        p.azimuthDeg = azimuth
        return p
    }

    private mutating func pairs(_ s: inout Scanner) throws -> [[Double]] {
        var numbers: [Double] = []
        try s.array { s in
            let before = numbers.count
            try s.array { numbers.append(try $0.number()) }
            guard numbers.count == before + 2 else { throw Unexpected() }
        }
        return shared(numbers)
    }

    /// The pairs of these numbers, one list for all that are equal.
    private mutating func shared(_ numbers: [Double]) -> [[Double]] {
        // -0.0 == 0.0: a list with one is not looked up, or it could come back with the other
        let isShared = !numbers.contains { $0 == 0 && $0.sign == .minus }
        if isShared, let list = lists[numbers] { return list }
        let list = stride(from: 0, to: numbers.count, by: 2).map { [numbers[$0], numbers[$0 + 1]] }
        if isShared { lists[numbers] = list }
        return list
    }

    // ── JSON ──

    struct Scanner {
        let bytes: UnsafeRawBufferPointer
        var at = 0

        init(_ bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

        /// The next byte that isn't white space, not passed; nil at the end.
        var next: UInt8? {
            mutating get {
                while at < bytes.count, bytes[at] == 0x20 || (bytes[at] >= 0x09 && bytes[at] <= 0x0d) { at += 1 }
                return at < bytes.count ? bytes[at] : nil
            }
        }

        private mutating func pass(_ c: Unicode.Scalar) throws {
            guard next == UInt8(ascii: c) else { throw Unexpected() }
            at += 1
        }

        mutating func end() throws { if next != nil { throw Unexpected() } }

        /// Calls `item` at each item of an array, which must pass it.
        mutating func array(_ item: (inout Scanner) throws -> Void) throws {
            try pass("[")
            if next == UInt8(ascii: "]") { at += 1; return }
            while true {
                _ = next
                try item(&self)
                if next == UInt8(ascii: ",") { at += 1 } else { return try pass("]") }
            }
        }

        /// Calls `member` at each value of an object, which must pass it, with where its name is (in its quotes).
        mutating func object(_ member: (inout Scanner, Range<Int>) throws -> Void) throws {
            try pass("{")
            if next == UInt8(ascii: "}") { at += 1; return }
            while true {
                guard next == UInt8(ascii: "\"") else { throw Unexpected() }
                let key = try skip()
                try pass(":")
                _ = next
                try member(&self, key)
                if next == UInt8(ascii: ",") { at += 1 } else { return try pass("}") }
            }
        }

        /// Where the value of a member of an object is.
        mutating func member(_ name: String) throws -> Range<Int>? {
            var found: Range<Int>?
            try object { s, key in
                let value = try s.skip()
                if s.plain(key) == name { found = value }
            }
            return found
        }

        /// Where the values of these members of an object are, in one pass.
        mutating func members(_ names: Set<String>) throws -> [String: Range<Int>] {
            var found: [String: Range<Int>] = [:]
            try object { s, key in
                let value = try s.skip()
                if let name = s.plain(key), names.contains(name) { found[name] = value }
            }
            return found
        }

        /// A name without its quotes; nil when it is written with escapes.
        func plain(_ key: Range<Int>) -> String? {
            let inside = bytes[(key.lowerBound + 1)..<(key.upperBound - 1)]
            return inside.contains(UInt8(ascii: "\\")) ? nil : String(decoding: inside, as: UTF8.self)
        }

        /// Passes a value and returns where it is. It is not checked: what is kept of it is decoded later.
        mutating func skip() throws -> Range<Int> {
            guard next != nil else { throw Unexpected() }
            let from = at
            var depth = 0
            while at < bytes.count {
                let c = bytes[at]
                switch c {
                case UInt8(ascii: "\""):
                    at += 1
                    while at < bytes.count, bytes[at] != UInt8(ascii: "\"") { at += bytes[at] == UInt8(ascii: "\\") ? 2 : 1 }
                    guard at < bytes.count else { throw Unexpected() }
                    at += 1
                    if depth == 0 { return from..<at }
                case UInt8(ascii: "["), UInt8(ascii: "{"):
                    depth += 1; at += 1
                case UInt8(ascii: "]"), UInt8(ascii: "}"), UInt8(ascii: ","):
                    if depth == 0 { // the end of a number or a word
                        guard at > from else { throw Unexpected() }
                        return from..<at
                    }
                    at += 1
                    if c != UInt8(ascii: ",") {
                        depth -= 1
                        if depth == 0 { return from..<at }
                    }
                default: at += 1
                }
            }
            guard depth == 0 else { throw Unexpected() }
            return from..<at
        }

        private static let powers: [Double] = [1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15]

        /// A number written plainly with at most 15 digits, as the server's are: then both parts of the division are exact, so the
        /// result is the nearest double, as any correct reader gives.
        mutating func number() throws -> Double {
            _ = next
            var i = at, digits = 0, decimals = 0, whole = 0
            var n = 0.0
            let isNegative = i < bytes.count && bytes[i] == UInt8(ascii: "-")
            if isNegative { i += 1 }
            let first = i
            var inDecimals = false
            loop: while i < bytes.count {
                switch bytes[i] {
                case UInt8(ascii: "0")...UInt8(ascii: "9"):
                    n = n * 10 + Double(bytes[i] - UInt8(ascii: "0"))
                    digits += 1
                    if inDecimals { decimals += 1 } else { whole += 1 }
                case UInt8(ascii: ".") where !inDecimals && whole > 0: inDecimals = true
                case UInt8(ascii: ","), UInt8(ascii: "]"), UInt8(ascii: "}"), 0x20, 0x09, 0x0a, 0x0d: break loop
                default: throw Unexpected() // an exponent, null, a string...
                }
                i += 1
            }
            guard whole > 0, digits <= 15, !inDecimals || decimals > 0, whole == 1 || bytes[first] != UInt8(ascii: "0") else { throw Unexpected() }
            at = i
            let v = n / Self.powers[decimals]
            return isNegative ? -v : v
        }
    }
}
