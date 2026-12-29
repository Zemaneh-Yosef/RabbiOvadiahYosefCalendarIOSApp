import Foundation

/// Temperature profiles along the sunrise / sunset direction from the refraction server's /v1/path-profiles
/// (path-atmosphere.js): its GFS forecast (~7 days), then typical air from its climatology. Dates must be loaded
/// (constructor range or prefetch) before the provider is asked; others answer nil.
final class ServerPathAtmosphere: @unchecked Sendable {
    struct Entry { let path: [PathProfile]; let key: String; let source: String }

    let env: DataEnvironment
    let latitude: Double, longitude: Double
    let root: String
    let sunsetAirCorrection: Bool
    let timeout: TimeInterval
    private let lock = NSLock()
    private var byKey: [String: Entry] = [:]
    private(set) var cycle: String?
    private(set) var lastError: Error?
    private var ranges: [(from: String, days: Int)] = []

    init(env: DataEnvironment, lat: Double, lon: Double, typical: Bool, sunsetAirCorrection: Bool = true, timeout: TimeInterval) {
        self.env = env
        latitude = lat
        longitude = lon
        root = "\(env.serverURL)/v1/path-profiles?airVersion=\(airVersion)&lat=\(jsFixed(lat, 4))&lon=\(jsFixed(lon, 4))" + (typical ? "&typical=1" : "")
        self.sunsetAirCorrection = sunsetAirCorrection
        self.timeout = timeout
    }

    /// `createServerPathAtmosphere`: loads `days` from yesterday (at the place's longitude) and returns. Never throws.
    static func create(_ env: DataEnvironment, _ lat: Double, _ lon: Double, days: Int = 31, typical: Bool = false, timeout: TimeInterval = 20) async -> ServerPathAtmosphere {
        let s = ServerPathAtmosphere(env: env, lat: lat, lon: lon, typical: typical, timeout: timeout)
        let yesterday = UTCCalendar.dateString(epochMs: env.now() - 86_400_000 + lon / 15 * 3_600_000)
        s.ranges.append((yesterday, days))
        await s.loadRange(yesterday, days)
        return s
    }

    /// Short hash of an event's profiles (djb2 over its JSON, as the site's hashProfiles).
    static func hashProfiles(_ profiles: JSONText.Node) -> String {
        let s = JSONText.stringify(profiles)
        var h: Int32 = 5381
        for u in s.utf16 { h = (h &<< 5) &+ h &+ Int32(u) }
        return String(UInt32(bitPattern: h), radix: 36)
    }

    /// Why it failed, or nil.
    private func load(_ from: String, _ days: Int) async -> Error? {
        do {
            let r = try await env.get("\(root)&from=\(from)&days=\(days)", timeout: timeout)
            if !r.ok { throw DataError.message("refraction server: HTTP \(r.status)") }
            let json = try r.json()
            if json["airVersion"]?.number != Double(airVersion) { throw DataError.message("incompatible terrain air version") }
            let jcycle = json["cycle"]?.string
            // the events again with their keys in order, for the hash of their profiles
            var ordered: [JSONText.Node] = []
            if let tree = try? JSONText.parse(r.body), case .array(let evs)? = JSONText.member(tree, "events") { ordered = evs }
            locked {
            for (n, e) in (json["events"]?.array ?? []).enumerated() {
                guard let profilesV = e["profiles"], let arr = profilesV.array, !arr.isEmpty,
                      let date = e["date"]?.string, let event = e["event"]?.string else { continue }
                let source = e["source"]?.string ?? ""
                let tag: String
                if source == "forecast" { tag = jcycle ?? "undefined" } else {
                    guard n < ordered.count, let op = JSONText.member(ordered[n], "profiles") else { continue }
                    tag = "\(source)#\(Self.hashProfiles(op))"
                }
                let m = sunsetAirCorrection && event == "sunset" && (source == "forecast" || source == "climatology-gfs") ? "gfs" : nil
                guard let profiles = try? profilesV.decode([PathProfile].self) else { continue }
                let path = m.map { DataSunsetAir.correctPath(profiles, $0) } ?? profiles
                if DataGuard.pathProblem(path) != nil { byKey["\(date)|\(event)"] = nil; continue }
                byKey["\(date)|\(event)"] = Entry(path: path, key: "srv|\(tag)|v\(airVersion)|\(latitude.compactString),\(longitude.compactString)|\(date)|\(event)\(m.map { "|air-\($0)1" } ?? "")", source: source)
            }
            if let c = jcycle, !c.isEmpty { cycle = c }
            }
            return nil
        } catch {
            return error
        }
    }

    private func locked(_ f: () -> Void) { lock.lock(); defer { lock.unlock() }; f() }

    /// Loads a range in parts; those that failed are asked for once more, after the others. `lastError` is then what still failed.
    /// Returns whether every part was answered.
    @discardableResult
    private func loadRange(_ from: String, _ days: Int) async -> Bool {
        guard let start = PlainDate(string: from) else { return false }
        var failed: [(String, Int)] = []
        for k in stride(from: 0, to: days, by: 120) {
            let part = (start.adding(days: k).description, min(120, days - k))
            if await load(part.0, part.1) != nil { failed.append(part) }
        }
        var problem: Error?
        for part in failed { problem = await load(part.0, part.1) ?? problem }
        let last = problem
        locked { lastError = last }
        return last == nil
    }

    /// Load a date range (e.g. a whole year before printing), in requests of up to 120 days.
    /// Returns whether all of it was answered.
    @discardableResult
    func prefetch(_ from: PlainDate, _ days: Int) async -> Bool {
        ranges.append((from.description, days))
        return await loadRange(from.description, days)
    }

    func refresh() async { for r in ranges { await loadRange(r.from, r.days) } }

    func spec(_ date: PlainDate, _ event: SolarEvent) -> AtmosphereSpec? {
        lock.lock(); defer { lock.unlock() }
        guard let e = byKey["\(date)|\(event.rawValue)"] else { return nil }
        // with its source: the inversion correction applies to climatology air (ROYSPACalculator.airIsPath)
        return AtmosphereSpec(source: e.source, path: e.path, key: e.key)
    }

    func sourceOf(_ date: PlainDate, _ event: SolarEvent) -> String? {
        lock.lock(); defer { lock.unlock() }
        return byKey["\(date)|\(event.rawValue)"]?.source
    }

    var eventCount: Int { lock.lock(); defer { lock.unlock() }; return byKey.count }

    var provider: AtmosphereProvider { ClosureAtmosphereProvider { [self] d, e, _ in spec(d, e) } }

    /// The events the server has a forecast for (not its climatology).
    var forecastProvider: AtmosphereProvider {
        ClosureAtmosphereProvider { [self] d, e, _ in spec(d, e).flatMap { $0.source == "forecast" ? $0 : nil } }
    }
}

/// `JSON.stringify(JSON.parse(text))` for parts of an answer: keys in their original order, numbers as JS prints them,
/// no whitespace. The server's profiles are hashed into the cache key the calculator caches traces by, so the text must
/// be the site's (Swift dictionaries don't keep key order).
enum JSONText {
    indirect enum Node {
        case scalar(String)                 // already in JS's output form
        case array([Node])
        case object([(String, Node)])
    }

    struct Parser {
        let b: [UInt8]
        var i = 0
        init(_ data: Data) { b = [UInt8](data) }

        mutating func ws() { while i < b.count, b[i] == 0x20 || b[i] == 0x0A || b[i] == 0x0D || b[i] == 0x09 { i += 1 } }

        mutating func value() throws -> Node {
            ws()
            guard i < b.count else { throw DataError.message("JSON ends early") }
            switch b[i] {
            case UInt8(ascii: "{"):
                i += 1; var out: [(String, Node)] = []
                ws(); if b[i] == UInt8(ascii: "}") { i += 1; return .object(out) }
                while true {
                    ws(); let k = try string(); ws()
                    guard b[i] == UInt8(ascii: ":") else { throw DataError.message("bad JSON") }
                    i += 1
                    let v = try value()
                    if let j = out.firstIndex(where: { $0.0 == k }) { out[j].1 = v } else { out.append((k, v)) }
                    ws()
                    if b[i] == UInt8(ascii: ",") { i += 1; continue }
                    guard b[i] == UInt8(ascii: "}") else { throw DataError.message("bad JSON") }
                    i += 1; return .object(out)
                }
            case UInt8(ascii: "["):
                i += 1; var out: [Node] = []
                ws(); if b[i] == UInt8(ascii: "]") { i += 1; return .array(out) }
                while true {
                    out.append(try value()); ws()
                    if b[i] == UInt8(ascii: ",") { i += 1; continue }
                    guard b[i] == UInt8(ascii: "]") else { throw DataError.message("bad JSON") }
                    i += 1; return .array(out)
                }
            case UInt8(ascii: "\""):
                var s = ""; JSONText.quote(try string(), &s); return .scalar(s)
            case UInt8(ascii: "t"): i += 4; return .scalar("true")
            case UInt8(ascii: "f"): i += 5; return .scalar("false")
            case UInt8(ascii: "n"): i += 4; return .scalar("null")
            default:
                let start = i
                while i < b.count, (b[i] >= 0x30 && b[i] <= 0x39) || b[i] == UInt8(ascii: "-") || b[i] == UInt8(ascii: "+")
                        || b[i] == UInt8(ascii: ".") || b[i] == UInt8(ascii: "e") || b[i] == UInt8(ascii: "E") { i += 1 }
                guard let d = Double(String(decoding: b[start..<i], as: UTF8.self)) else { throw DataError.message("bad JSON number") }
                return .scalar(d.compactString)
            }
        }

        mutating func string() throws -> String {
            guard b[i] == UInt8(ascii: "\"") else { throw DataError.message("bad JSON string") }
            let start = i
            i += 1
            while i < b.count, b[i] != UInt8(ascii: "\"") { if b[i] == UInt8(ascii: "\\") { i += 1 }; i += 1 }
            i += 1
            return try JSONDecoder().decode(String.self, from: Data(b[start..<i]))
        }
    }

    static func parse(_ data: Data) throws -> Node { var p = Parser(data); return try p.value() }

    static func stringify(_ n: Node) -> String { var out = ""; write(n, &out); return out }

    private static func write(_ n: Node, _ out: inout String) {
        switch n {
        case .scalar(let s): out += s
        case .array(let a):
            out += "["
            for (i, x) in a.enumerated() { if i > 0 { out += "," }; write(x, &out) }
            out += "]"
        case .object(let o):
            out += "{"
            for (i, kv) in o.enumerated() { if i > 0 { out += "," }; quote(kv.0, &out); out += ":"; write(kv.1, &out) }
            out += "}"
        }
    }

    static func quote(_ s: String, _ out: inout String) {
        out += "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        out += "\""
    }

    /// A member of an object node.
    static func member(_ n: Node, _ key: String) -> Node? {
        if case .object(let o) = n { return o.first { $0.0 == key }?.1 }
        return nil
    }
}
