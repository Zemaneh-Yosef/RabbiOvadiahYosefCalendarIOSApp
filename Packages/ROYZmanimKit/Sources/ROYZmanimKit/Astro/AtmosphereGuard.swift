// AtmosphereGuard.swift — the pure checks of atmosphere-guard.js (values no air or ground can have, jumps against
// the place's climate) and climate-envelope.js (the server's 5-degree climate envelope, held for the guard).

import Foundation

public enum AtmosphereGuard {
    public enum Limits {
        public static let surfaceC = (-95.0, 60.0)
        public static let aloftC = (-110.0, 60.0)
        public static let seaLevelMb = (860.0, 1090.0)
        public static let groundM = (-500.0, 9000.0)
        public static let profileTopM = 80000.0
        public static let skinC = (-95.0, 75.0)
        public static let dewBelowC = 0.5
        public static let dewMinC = -120.0
        public static let rhPercent = (0.0, 105.0)
        public static let aod = (0.0, 10.0)
        public static let coolingC = (5.0, 0.05)
        public static let warmingC = (20.0, 0.1)
        public static let hypsometricTolerance = 0.15
        public static let hypsometricSlackM = 30.0
        public static let maxAnomalyC = 45.0
        public static let spikeC = 15.0
        public static let spikeMb = 10.0
        public static let profileMaxKm = 1000.0
        public static let observerAboveGroundM = 1000.0
        public static let horizonMaxKm = 500.0
        public static let horizonMaxDeg = 60.0
        public static let horizonPlaceKm = 5.0
    }

    static let RD = 287.05, G = 9.80665

    // MARK: Reporting (console.warn once per message in JS)

    private static let reportLock = NSLock()
    private static var reported = Set<String>()
    private static var _reporter: (@Sendable (String) -> Void)? = nil

    /// Where refusals are reported (once each); default: nowhere.
    public static var reporter: (@Sendable (String) -> Void)? {
        get { reportLock.lock(); defer { reportLock.unlock() }; return _reporter }
        set { reportLock.lock(); _reporter = newValue; reportLock.unlock() }
    }

    public static func report(_ what: String, kind: String = "weather data") {
        reportLock.lock()
        if reported.contains(what) { reportLock.unlock(); return }
        reported.insert(what)
        if reported.count > 200 { reported.removeAll() }
        let r = _reporter
        reportLock.unlock()
        r?("\(kind) refused: \(what)")
    }

    @inline(__always) static func within(_ v: Double?, _ range: (Double, Double)) -> Bool {
        guard let v = v, v.isFinite else { return false }
        return v >= range.0 && v <= range.1
    }

    static func fmt(_ v: Double?) -> String {
        guard let v = v else { return "undefined" }
        if v.isNaN { return "NaN" }
        if v == v.rounded() && abs(v) < 1e15 { return String(Int64(v)) }
        return "\(v)"
    }

    /// Pressure at height h carried to sea level with the air's own temperature, hPa.
    public static func seaLevelPressure(_ pMb: Double, _ heightM: Double, _ tC: Double) -> Double {
        pMb * exp(G * heightM / (RD * (tC + 273.15 + 0.00325 * heightM)))
    }

    /// Why a surface spec cannot be real air, or nil if it can.
    public static func surfaceProblem(_ spec: AtmosphereSpec) -> String? {
        let t = spec.temperatureC
        if !within(t, Limits.surfaceC) { return "temperature \(fmt(t)) C" }
        let t0 = t!
        if let h = spec.heightM, !within(h, Limits.groundM) { return "height \(fmt(h)) m" }
        if let p = spec.pressureMb {
            if !p.isFinite || p <= 0 { return "pressure \(fmt(p)) hPa" }
            let slp = seaLevelPressure(p, spec.heightM ?? 0, t0)
            let range = spec.heightM != nil ? Limits.seaLevelMb : (250, Limits.seaLevelMb.1)
            if !within(spec.heightM != nil ? slp : p, range) {
                return "pressure \(fmt(p)) hPa at \(spec.heightM.map(fmt) ?? "?") m"
            }
        }
        if let d = spec.dewPointC, !d.isFinite || d > t0 + Limits.dewBelowC || d < Limits.dewMinC {
            return "dew point \(fmt(d)) C with air at \(fmt(t0)) C"
        }
        if let rh = spec.relativeHumidity, !within(rh, Limits.rhPercent) { return "relative humidity \(fmt(rh))%" }
        return nil
    }

    /// Why a path cannot be real air, or nil if it can.
    public static func pathProblem(_ path: [PathProfile]) -> String? {
        if path.isEmpty { return "empty path" }
        for col in path {
            let at = "at \(fmt(col.distanceKm)) km"
            if !within(col.distanceKm, (0, Limits.profileMaxKm)) { return "profile distance \(fmt(col.distanceKm)) km" }
            if let s = col.skinC, !within(s, Limits.skinC) { return "water \(fmt(s)) C \(at)" }
            let lv = col.levels
            if lv.count < 2 { return "profile with \(lv.count) levels \(at)" }
            for i in lv.indices {
                let h = lv[i].h, t = lv[i].t, p = lv[i].p
                if !within(h, (Limits.groundM.0, Limits.profileTopM)) { return "level height \(fmt(h)) m \(at)" }
                let tr = h <= Limits.groundM.1 && i == 0 ? Limits.surfaceC : Limits.aloftC
                if !within(t, tr) { return "\(fmt(t)) C at \(fmt(h)) m \(at)" }
                if !p.isFinite || p <= 0 || p > Limits.seaLevelMb.1 + 30 { return "\(fmt(p)) hPa at \(fmt(h)) m \(at)" }
                if let td = lv[i].td, !td.isFinite || td > t + Limits.dewBelowC || td < Limits.dewMinC {
                    return "dew point \(fmt(td)) C with air at \(fmt(t)) C, \(fmt(h)) m \(at)"
                }
                if let rh = lv[i].rh, !within(rh, Limits.rhPercent) { return "relative humidity \(fmt(rh))% at \(fmt(h)) m \(at)" }
                if i == 0 {
                    if !within(seaLevelPressure(p, h, t), Limits.seaLevelMb) { return "\(fmt(p)) hPa at \(fmt(h)) m \(at)" }
                    continue
                }
                let b = lv[i - 1], dz = h - b.h
                if !(dz > 0) { return "levels not rising (\(fmt(b.h)) m, then \(fmt(h)) m) \(at)" }
                if !(p < b.p) { return "pressure not falling (\(fmt(b.p)) hPa at \(fmt(b.h)) m, \(fmt(p)) hPa at \(fmt(h)) m) \(at)" }
                let thick = RD * ((b.t + t) / 2 + 273.15) / G * log(b.p / p)
                if abs(thick - dz) > Limits.hypsometricTolerance * dz + Limits.hypsometricSlackM {
                    return "\(fmt(b.p)) -> \(fmt(p)) hPa over \(String(format: "%.0f", dz)) m (the air says \(String(format: "%.0f", thick)) m) \(at)"
                }
                let dt = t - b.t
                if -dt > Limits.coolingC.0 + Limits.coolingC.1 * dz || dt > Limits.warmingC.0 + Limits.warmingC.1 * dz {
                    return "\(fmt(b.t)) -> \(fmt(t)) C over \(String(format: "%.0f", dz)) m \(at)"
                }
            }
        }
        return nil
    }

    /// Why a spec (surface or path) cannot be real air, or nil if it can.
    public static func specProblem(_ spec: AtmosphereSpec?) -> String? {
        guard let spec = spec else { return nil }
        if let path = spec.path { return pathProblem(path) }
        return surfaceProblem(spec)
    }

    /// The ground temperature a spec describes (the path's nearest column's lowest level); NaN if none.
    public static func groundTemperature(_ spec: AtmosphereSpec?) -> Double {
        guard let spec = spec else { return .nan }
        guard let path = spec.path else { return spec.temperatureC ?? .nan }
        var best: PathProfile? = nil
        for col in path where best == nil || col.distanceKm < best!.distanceKm { best = col }
        return best?.levels.first?.t ?? .nan
    }

    /// The height of the temperature groundTemperature reads, else the observer's; 0 if none.
    public static func groundHeight(_ spec: AtmosphereSpec?, _ place: ProviderPlace?) -> Double {
        var h = Double.nan
        if let path = spec?.path {
            var best: PathProfile? = nil
            for col in path where best == nil || col.distanceKm < best!.distanceKm { best = col }
            h = best?.levels.first?.h ?? .nan
        } else { h = spec?.heightM ?? .nan }
        if !h.isFinite { h = place?.elevation ?? .nan }
        return h.isFinite ? h : 0
    }

    /// Why a spec's ground temperature is too far from the place's climate, or nil.
    public static func anomalyProblem(_ spec: AtmosphereSpec, month: Int, place: ProviderPlace?, normalC: Double = .nan) -> String? {
        let here = groundTemperature(spec)
        if !here.isFinite { return nil }
        if normalC.isFinite {
            return abs(here - normalC) > Limits.maxAnomalyC ? "\(fmt(here)) C against a normal of \(String(format: "%.1f", normalC)) C" : nil
        }
        let h = groundHeight(spec, place)
        guard let place = place, let range = ClimateEnvelopeStore.shared.envelopeAt(place.latitude, place.longitude, month, h) else { return nil }
        return here < range.0 - Limits.maxAnomalyC || here > range.1 + Limits.maxAnomalyC
            ? "\(fmt(here)) C at \(String(format: "%.0f", h)) m, outside this place's climate (\(String(format: "%.0f", range.0))..\(String(format: "%.0f", range.1)) C)" : nil
    }

    /// One value of an hourly series (cleanSeries' input).
    public struct SeriesValue: Sendable, Hashable {
        public var start: Double
        public var end: Double
        public var value: Double
        public init(start: Double, end: Double, value: Double) { self.start = start; self.end = end; self.value = value }
    }

    public enum SeriesKind: String, Sendable { case temperature, dew, pressure }

    /// Hourly intervals with the impossible values and the lone spikes taken out.
    public static func cleanSeries(_ series: [SeriesValue], _ kind: SeriesKind, source: String = "forecast") -> [SeriesValue] {
        let range = kind == .pressure ? (250, Limits.seaLevelMb.1 + 30) : kind == .dew ? (Limits.dewMinC, Limits.surfaceC.1) : Limits.surfaceC
        let spike = kind == .pressure ? Limits.spikeMb : Limits.spikeC
        let ok = series.filter { within($0.value, range) }
        if ok.count < series.count { report("\(source): \(series.count - ok.count) \(kind.rawValue) values out of range") }
        var out: [SeriesValue] = []
        for (i, x) in ok.enumerated() {
            guard i > 0, i + 1 < ok.count else { out.append(x); continue }
            let a = ok[i - 1], b = ok[i + 1]
            let da = x.value - a.value, db = x.value - b.value
            let lone = abs(da) > spike && abs(db) > spike && signum(da) == signum(db) && abs(a.value - b.value) < spike / 3
            if lone { report("\(source): a lone \(kind.rawValue) spike (\(fmt(a.value)), \(fmt(x.value)), \(fmt(b.value)))") }
            else { out.append(x) }
        }
        return out
    }

    static func signum(_ x: Double) -> Double { x > 0 ? 1 : x < 0 ? -1 : x }

    static let EARTH_M = 6371000.0, KM_PER_DEG = 111.195

    /// Why a horizon set cannot be this location's terrain, or nil if it can.
    public static func horizonProblem(_ set: HorizonSet, _ lat: Double, _ lon: Double) -> String? {
        let points = set.points
        if points.isEmpty { return "no points" }
        let placeDeg = Limits.horizonPlaceKm / KM_PER_DEG
        let b = set.area?.bbox
        let box: [Double]? = b.flatMap { $0.count == 4 && $0.allSatisfy { $0.isFinite } ? $0 : nil }
        if let box = box {
            let m = 1 / KM_PER_DEG, cs = max(0.01, cos(lat * Double.pi / 180))
            if !(lat >= box[0] - m && lat <= box[2] + m && lon >= box[1] - m / cs && lon <= box[3] + m / cs) {
                return "area \(set.area?.name ?? set.area?.id ?? "") [\(box.map(fmt).joined(separator: ","))] does not contain \(fmt(lat)), \(fmt(lon))"
            }
        }
        for p in points {
            if !within(p.lat, (-90, 90)) || !within(p.lon, (-180, 180)) { return "observer at \(fmt(p.lat)), \(fmt(p.lon))" }
            if let box = box {
                let m = 1 / KM_PER_DEG, cs = max(0.01, cos(p.lat * Double.pi / 180))
                if !(p.lat >= box[0] - m && p.lat <= box[2] + m && p.lon >= box[1] - m / cs && p.lon <= box[3] + m / cs) {
                    return "observer at \(fmt(p.lat)), \(fmt(p.lon)), outside its area"
                }
            } else {
                let dy = p.lat - lat, dx = (((p.lon - lon).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180) * cos(lat * Double.pi / 180)
                if hypot(dx, dy) > placeDeg { return "observer at \(fmt(p.lat)), \(fmt(p.lon)), more than \(fmt(Limits.horizonPlaceKm)) km from \(fmt(lat)), \(fmt(lon))" }
            }
            let ground = p.ground
            if !within(ground, Limits.groundM) { return "ground \(fmt(ground)) m at \(fmt(p.lat)), \(fmt(p.lon))" }
            if !within(p.height, (Limits.groundM.0, Limits.groundM.1 + Limits.observerAboveGroundM)) {
                return "observer \(fmt(p.height)) m at \(fmt(p.lat)), \(fmt(p.lon))"
            }
            for event in SolarEvent.allCases {
                // (a stored one's directions were checked before they were stored, and its checksum says they are still the same)
                guard let entries = p.horizon(event), entries.stored == nil else { continue }
                for e in entries {
                    if !within(e.azimuthDeg, (-360, 720)) { return "\(event.rawValue) azimuth \(fmt(e.azimuthDeg))" }
                    if e.distanceKm == nil, let el = e.elevationDeg {
                        if !within(el, (-90, Limits.horizonMaxDeg)) { return "\(event.rawValue) horizon \(fmt(el)) deg at \(fmt(e.azimuthDeg))" }
                        continue
                    }
                    var why = terrainPointProblem(p.height, e.distanceKm, e.heightM)
                    if why == nil, let alts = e.alternates {
                        why = alts.lazy.map { terrainPointProblem(p.height, $0.count > 0 ? $0[0] : nil, $0.count > 1 ? $0[1] : nil) }.first { $0 != nil } ?? nil
                    }
                    if why == nil, let fl = e.floorM, !within(fl, Limits.groundM) { why = "floor \(fmt(fl)) m" }
                    if let why = why { return "\(event.rawValue) horizon at \(fmt(e.azimuthDeg)) deg from \(fmt(p.lat)), \(fmt(p.lon)): \(why)" }
                }
            }
        }
        for (name, entries) in [("moonrise", set.moon?.moonrise), ("moonset", set.moon?.moonset)] {
            guard let entries = entries else { continue }
            for e in entries {
                if !within(e.observerM, (Limits.groundM.0, Limits.groundM.1 + Limits.observerAboveGroundM)) { return "\(name) observer \(fmt(e.observerM)) m" }
                if let why = terrainPointProblem(e.observerM, e.distanceKm, e.heightM) { return "\(name) horizon at \(fmt(e.azimuthDeg)) deg: \(why)" }
            }
        }
        return nil
    }

    static func terrainPointProblem(_ eyeM: Double, _ km: Double?, _ hM: Double?) -> String? {
        if !within(km, (0, Limits.horizonMaxKm)) || km == 0 { return "distance \(fmt(km)) km" }
        if !within(hM, Limits.groundM) { return "terrain \(fmt(hM)) m" }
        let d = km! * 1000, th = d / EARTH_M
        let r1 = EARTH_M + eyeM, r2 = EARTH_M + hM!
        let deg = atan2(r2 * cos(th) - r1, r2 * sin(th)) * 180 / Double.pi
        return deg > Limits.horizonMaxDeg ? "\(fmt(hM)) m at \(fmt(km)) km is \(String(format: "%.1f", deg)) deg up" : nil
    }

    /// An aerosol optical depth if it can be real, else nil.
    public static func plausibleAod(_ v: Double?) -> Double? {
        within(v, Limits.aod) ? v : nil
    }
}

// MARK: - Climate envelope (climate-envelope.js)

/// The server's climate envelopes loaded so far, for the guard to read synchronously.
public final class ClimateEnvelopeStore: @unchecked Sendable {
    public static let shared = ClimateEnvelopeStore()
    static let RES = 5.0
    private let lock = NSLock()
    private var loaded: [String: ClimateEnvelope] = [:]

    public init() {}

    /// The id of the cell holding a place (the server's 5-degree grid), "south,west".
    public static func cellId(_ lat: Double, _ lon: Double) -> String {
        let south = -90 + RES * min(180 / RES - 1, floor((lat + 90) / RES))
        let n = 360 / RES
        let west = -180 + RES * ((floor((lon + 180) / RES)).truncatingRemainder(dividingBy: n) + n).truncatingRemainder(dividingBy: n)
        return "\(AtmosphereGuard.fmt(south)),\(AtmosphereGuard.fmt(west))"
    }

    /// Whether an answer is a usable envelope.
    public static func isValid(_ e: ClimateEnvelope) -> Bool {
        let ok: ([Double]) -> Bool = { $0.count == 12 && $0.allSatisfy { $0.isFinite } }
        return e.cell.south.isFinite && e.cell.west.isFinite && e.cell.res == RES && ok(e.seaLevelC.min) && ok(e.seaLevelC.max)
            && e.lapseKPerM.isFinite && zip(e.seaLevelC.min, e.seaLevelC.max).allSatisfy { $0 <= $1 }
    }

    /// Hold an envelope for its cell (ignored unless valid).
    public func set(_ e: ClimateEnvelope) {
        guard Self.isValid(e) else { return }
        lock.lock(); loaded["\(AtmosphereGuard.fmt(e.cell.south)),\(AtmosphereGuard.fmt(e.cell.west))"] = e; lock.unlock()
    }

    public func removeAll() { lock.lock(); loaded.removeAll(); lock.unlock() }

    /// [lo, hi] (C) at height h for a place and month 1...12, widened by the neighbouring months; nil when not loaded.
    public func envelopeAt(_ lat: Double, _ lon: Double, _ month: Int, _ h: Double) -> (Double, Double)? {
        if !lat.isFinite || !lon.isFinite { return nil }
        lock.lock(); let e = loaded[Self.cellId(lat, lon)]; lock.unlock()
        guard let e = e else { return nil }
        var lo = Double.infinity, hi = -Double.infinity
        for m in [month - 2, month - 1, month] {
            let k = ((m + 12) % 12 + 12) % 12
            lo = min(lo, e.seaLevelC.min[k]); hi = max(hi, e.seaLevelC.max[k])
        }
        let drop = e.lapseKPerM * (h.isFinite ? h : 0)
        return (lo - drop, hi - drop)
    }
}
