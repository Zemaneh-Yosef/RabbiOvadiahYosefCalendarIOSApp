import Foundation

// The pieces of the calculator's own files (royzmanim-spa-corrections.js chainProviders / monthlyClimate,
// atmosphere-guard.js, sunset-air.js) that refraction-data.js composes its providers from. The calculator port
// (Sources/ROYZmanimKit/Astro) owns these; until it has them, the data layer carries these internal copies under
// Data-prefixed names. When the Astro port lands them, point these at it and delete the bodies.

/// atmosphere-guard.js: values no air (or ground) can have are refused, and the next source is used instead.
enum DataGuard {
    static let surfaceC = (-95.0, 60.0)
    static let aloftC = (-110.0, 60.0)
    static let seaLevelMb = (860.0, 1090.0)
    static let groundM = (-500.0, 9000.0)
    static let profileTopM = 80000.0
    static let skinC = (-95.0, 75.0)
    static let dewBelowC = 0.5
    static let dewMinC = -120.0
    static let rhPercent = (0.0, 105.0)
    static let aod = (0.0, 10.0)
    static let cooling = (5.0, 0.05)
    static let warming = (20.0, 0.1)
    static let hypsometricTolerance = 0.15
    static let hypsometricSlackM = 30.0
    static let maxAnomalyC = 45.0
    static let spikeC = 15.0
    static let spikeMb = 10.0
    static let profileMaxKm = 1000.0
    static let observerAboveGroundM = 1000.0
    static let horizonMaxKm = 500.0
    static let horizonMaxDeg = 60.0
    static let horizonPlaceKm = 5.0
    static let rd = 287.05, g = 9.80665
    static let earthM = 6_371_000.0, kmPerDeg = 111.195

    @inline(__always) static func within(_ v: Double?, _ r: (Double, Double)) -> Bool {
        guard let v = v, v.isFinite else { return false }
        return v >= r.0 && v <= r.1
    }

    static func seaLevelPressure(_ pMb: Double, _ heightM: Double, _ tC: Double) -> Double {
        pMb * exp(g * heightM / (rd * (tC + 273.15 + 0.00325 * heightM)))
    }

    static func surfaceProblem(_ s: AtmosphereSpec) -> String? {
        guard let t = s.temperatureC, within(t, surfaceC) else { return "temperature \(s.temperatureC.map(JSFormat.string) ?? "undefined") C" }
        if let h = s.heightM, !within(h, groundM) { return "height \(JSFormat.string(h)) m" }
        if let p = s.pressureMb {
            if !p.isFinite || p <= 0 { return "pressure \(JSFormat.string(p)) hPa" }
            let slp = seaLevelPressure(p, s.heightM ?? 0, t)
            let range = s.heightM != nil ? seaLevelMb : (250, seaLevelMb.1)
            if !within(s.heightM != nil ? slp : p, range) { return "pressure \(JSFormat.string(p)) hPa" }
        }
        if let td = s.dewPointC, !td.isFinite || td > t + dewBelowC || td < dewMinC { return "dew point \(JSFormat.string(td)) C" }
        if let rh = s.relativeHumidity, !within(rh, rhPercent) { return "relative humidity \(JSFormat.string(rh))%" }
        return nil
    }

    static func pathProblem(_ path: [PathProfile]) -> String? {
        if path.isEmpty { return "empty path" }
        for col in path {
            let at = "at \(JSFormat.string(col.distanceKm)) km"
            if !within(col.distanceKm, (0, profileMaxKm)) { return "profile distance \(JSFormat.string(col.distanceKm)) km" }
            if let s = col.skinC, !within(s, skinC) { return "water \(JSFormat.string(s)) C \(at)" }
            let lv = col.levels
            if lv.count < 2 { return "profile with \(lv.count) levels \(at)" }
            for i in 0..<lv.count {
                let h = lv[i].h, t = lv[i].t, p = lv[i].p
                if !within(h, (groundM.0, profileTopM)) { return "level height \(h) m \(at)" }
                let tr = h <= groundM.1 && i == 0 ? surfaceC : aloftC
                if !within(t, tr) { return "\(t) C at \(h) m \(at)" }
                if !p.isFinite || p <= 0 || p > seaLevelMb.1 + 30 { return "\(p) hPa at \(h) m \(at)" }
                if let td = lv[i].td, !td.isFinite || td > t + dewBelowC || td < dewMinC { return "dew point \(td) C \(at)" }
                if let rh = lv[i].rh, !within(rh, rhPercent) { return "relative humidity \(rh)% \(at)" }
                if i == 0 {
                    if !within(seaLevelPressure(p, h, t), seaLevelMb) { return "\(p) hPa at \(h) m \(at)" }
                    continue
                }
                let b = lv[i - 1], dz = h - b.h
                if !(dz > 0) { return "levels not rising \(at)" }
                if !(p < b.p) { return "pressure not falling \(at)" }
                let thick = rd * ((b.t + t) / 2 + 273.15) / g * log(b.p / p)
                if abs(thick - dz) > hypsometricTolerance * dz + hypsometricSlackM { return "hypsometric \(at)" }
                let dt = t - b.t
                if -dt > cooling.0 + cooling.1 * dz || dt > warming.0 + warming.1 * dz { return "lapse \(at)" }
            }
        }
        return nil
    }

    static func specProblem(_ s: AtmosphereSpec) -> String? {
        if let path = s.path { return pathProblem(path) }
        return surfaceProblem(s)
    }

    static func groundTemperature(_ s: AtmosphereSpec?) -> Double {
        guard let s = s else { return .nan }
        guard let path = s.path else { return s.temperatureC ?? .nan }
        var best: PathProfile? = nil
        for c in path where best == nil || c.distanceKm < best!.distanceKm { best = c }
        return best?.levels.first?.t ?? .nan
    }

    static func groundHeight(_ s: AtmosphereSpec, _ place: ProviderPlace?) -> Double {
        var h = Double.nan
        if let path = s.path {
            var best: PathProfile? = nil
            for c in path where best == nil || c.distanceKm < best!.distanceKm { best = c }
            h = best?.levels.first?.h ?? .nan
        } else { h = s.heightM ?? .nan }
        if !h.isFinite { h = place?.elevation ?? .nan }
        return h.isFinite ? h : 0
    }

    static func anomalyProblem(_ s: AtmosphereSpec, _ date: PlainDate, _ place: ProviderPlace?, normalC: Double) -> String? {
        let here = groundTemperature(s)
        guard here.isFinite else { return nil }
        if normalC.isFinite { return abs(here - normalC) > maxAnomalyC ? "\(here) C against a normal of \(normalC) C" : nil }
        guard let place = place else { return nil }
        let h = groundHeight(s, place)
        guard let r = DataClimateEnvelopes.shared.envelope(at: place.latitude, place.longitude, month: date.month, heightM: h) else { return nil }
        return here < r.0 - maxAnomalyC || here > r.1 + maxAnomalyC ? "\(here) C outside this place's climate" : nil
    }

    /// Hourly values with the impossible ones and the lone spikes taken out (`cleanSeries`).
    enum SeriesKind { case temperature, dew, pressure }
    static func cleanSeries(_ series: [Interval], _ kind: SeriesKind) -> [Interval] {
        let range = kind == .pressure ? (250, seaLevelMb.1 + 30) : kind == .dew ? (dewMinC, surfaceC.1) : surfaceC
        let spike = kind == .pressure ? spikeMb : spikeC
        let ok = series.filter { within($0.value, range) }
        var out: [Interval] = []
        out.reserveCapacity(ok.count)
        for i in 0..<ok.count {
            guard i > 0, i < ok.count - 1 else { out.append(ok[i]); continue }
            let a = ok[i - 1], b = ok[i + 1], x = ok[i]
            let da = x.value - a.value, db = x.value - b.value
            let lone = abs(da) > spike && abs(db) > spike && sign(da) == sign(db) && abs(a.value - b.value) < spike / 3
            if !lone { out.append(x) }
        }
        return out
    }

    @inline(__always) static func sign(_ x: Double) -> Double { x > 0 ? 1 : x < 0 ? -1 : x }

    /// An aerosol optical depth if it can be real, else nil.
    static func plausibleAod(_ v: Double?) -> Double? { within(v, aod) ? v : nil }

    /// Why a horizon set from the server cannot be this location's terrain, or nil (`horizonProblem`).
    static func horizonProblem(_ set: JSONValue, lat: Double, lon: Double) -> String? {
        guard let points = set["points"]?.array, !points.isEmpty else { return set.object == nil ? "not a horizon" : "no points" }
        let placeDeg = horizonPlaceKm / kmPerDeg
        let bv = set["area"]?["bbox"]?.array
        let box: [Double]? = bv.flatMap { a in
            let v = a.compactMap { $0.number }
            return a.count == 4 && v.count == 4 ? v : nil
        }
        let m = 1 / kmPerDeg
        if let box = box {
            let cosv = max(0.01, cos(lat * .pi / 180))
            if !(lat >= box[0] - m && lat <= box[2] + m && lon >= box[1] - m / cosv && lon <= box[3] + m / cosv) {
                return "area does not contain \(lat), \(lon)"
            }
        }
        for p in points {
            guard let plat = p["lat"]?.number, let plon = p["lon"]?.number, within(plat, (-90, 90)), within(plon, (-180, 180))
            else { return "observer position" }
            if let box = box {
                let cosv = max(0.01, cos(plat * .pi / 180))
                if !(plat >= box[0] - m && plat <= box[2] + m && plon >= box[1] - m / cosv && plon <= box[3] + m / cosv) {
                    return "observer at \(plat), \(plon), outside its area"
                }
            } else {
                let dy = plat - lat, dx = (jsMod(jsMod(plon - lon, 360) + 540, 360) - 180) * cos(lat * .pi / 180)
                if hypot(dx, dy) > placeDeg { return "observer more than \(horizonPlaceKm) km away" }
            }
            let height = p["height"]?.number
            let groundV = p["ground"].flatMap { $0.isNull ? nil : $0 }
            let ground = groundV != nil ? groundV!.number : height
            if !within(ground, groundM) { return "ground" }
            if !within(height, (groundM.0, groundM.1 + observerAboveGroundM)) { return "observer height" }
            for ev in ["sunrise", "sunset"] {
                guard let entriesV = p[ev], !entriesV.isNull else { continue }
                guard let entries = entriesV.array else { return "\(ev) horizon" }
                for e in entries {
                    if !within(e["azimuthDeg"]?.number, (-360, 720)) { return "\(ev) azimuth" }
                    if e["distanceKm"] == nil, let el = e["elevationDeg"] {
                        if !within(el.number, (-90, horizonMaxDeg)) { return "\(ev) horizon angle" }
                        continue
                    }
                    if let why = terrainPointProblem(height!, e["distanceKm"]?.number, e["heightM"]?.number) { return why }
                    if let alts = e["alternates"]?.array {
                        for a in alts { if let why = terrainPointProblem(height!, a[0]?.number, a[1]?.number) { return why } }
                    }
                    if let f = e["floorM"], !f.isNull, !within(f.number, groundM) { return "floor" }
                }
            }
        }
        for ev in ["moonrise", "moonset"] {
            guard let entries = set["moon"]?[ev]?.array else { continue }
            for e in entries {
                guard let obs = e["observerM"]?.number, within(obs, (groundM.0, groundM.1 + observerAboveGroundM)) else { return "\(ev) observer" }
                if let why = terrainPointProblem(obs, e["distanceKm"]?.number, e["heightM"]?.number) { return why }
            }
        }
        return nil
    }

    static func terrainPointProblem(_ eyeM: Double, _ km: Double?, _ hM: Double?) -> String? {
        guard let km = km, within(km, (0, horizonMaxKm)), km != 0 else { return "distance" }
        guard let hM = hM, within(hM, groundM) else { return "terrain" }
        let d = km * 1000, th = d / earthM
        let r1 = earthM + eyeM, r2 = earthM + hM
        let deg = atan2(r2 * cos(th) - r1, r2 * sin(th)) * 180 / .pi
        return deg > horizonMaxDeg ? "terrain angle" : nil
    }
}

/// sunset-air.js: the lowest 200 m of sunset air corrected with the coefficients fitted for the model it came from.
enum DataSunsetAir {
    static let heightsM: [Double] = [25, 50, 100, 200]
    static let coefficients: [String: [[Double]]] = [
        "gfs": [[-0.0912, 0.2659], [-0.2151, 0.2745], [-0.4609, 0.2952], [-0.7808, 0.4320]],
        "hrrr": [[-0.0852, 0.1820], [-0.1953, 0.2460], [-0.4746, 0.2834], [-0.9834, 0.3164]],
        "gem": [[0.1108, 0.2327], [0.0916, 0.3088], [0.0216, 0.3605], [0.0511, 0.5056]],
        "icon": [[0.0029, 0.4891], [-0.0435, 0.6260], [-0.1806, 0.7552], [0, 1]],
    ]
    static let g0 = 9.80665, rDry = 287.05, nearLevelGapM = 15.0

    static func interp(_ zs: [Double], _ ts: [Double], _ z: Double) -> Double {
        if z <= zs[0] { return ts[0] }
        for i in 0..<(zs.count - 1) where z <= zs[i + 1] {
            return ts[i] + (ts[i + 1] - ts[i]) * (z - zs[i]) / (zs[i + 1] - zs[i])
        }
        return .nan
    }

    static func correctColumn(_ prof: PathProfile, _ model: String) -> PathProfile {
        guard let coef = coefficients[model], prof.water != true else { return prof }
        // a stable sort, as Array.prototype.sort
        let levels = prof.levels.enumerated().sorted { $0.element.h < $1.element.h || ($0.element.h == $1.element.h && $0.offset < $1.offset) }.map { $0.element }
        guard levels.count >= 2 else { return prof }
        let l0 = levels[0], ground = l0.h - 2
        let zs = levels.map { $0.h - ground }, ts = levels.map { $0.t }
        let top = heightsM[heightsM.count - 1]
        if zs[zs.count - 1] < top + 2 { return prof }
        var out = [l0]
        for (k, h) in heightsM.enumerated() {
            let rise = interp(zs, ts, h + 2) - l0.t
            let t = l0.t + coef[k][0] + coef[k][1] * rise
            let z = ground + 2 + h, prev = out[out.count - 1]
            let p = prev.p * exp(-g0 * (z - prev.h) / (rDry * ((t + prev.t) / 2 + 273.15)))
            out.append(ProfileLevel(h: z, t: t, p: p))
        }
        for l in levels where l.h - (ground + 2 + top) > nearLevelGapM { out.append(l) }
        var r = prof
        r.levels = out
        return r
    }

    static func correctPath(_ path: [PathProfile], _ model: String) -> [PathProfile] { path.map { correctColumn($0, model) } }
}

/// chainProviders / monthlyClimate (royzmanim-spa-corrections.js).
enum DataProviders {
    static let midMonthDoy: [Double] = [15.5, 45, 74.5, 105, 135.5, 166, 196.5, 227.5, 258, 288.5, 319, 349.5]

    static func interpolateMonthly(_ values: [Double], _ doy: Int) -> Double {
        for i in 0..<12 {
            let a = midMonthDoy[i], b = i < 11 ? midMonthDoy[i + 1] : midMonthDoy[0] + 365
            let d = Double(doy) < midMonthDoy[0] ? Double(doy + 365) : Double(doy)
            if d >= a && d <= b { return values[i] + (values[(i + 1) % 12] - values[i]) * (d - a) / (b - a) }
        }
        return values[0]
    }

    /// A provider from monthly normals: sunrise from minC, sunset from meanC (and the dew points when present).
    static func monthlyClimate(_ n: ClimateNormals) -> AtmosphereProvider? {
        guard n.minC.count == 12, n.meanC.count == 12 else { return nil }
        return ClosureAtmosphereProvider(climatology: true) { date, event, _ in
            let doy = date.dayOfYear
            var s = AtmosphereSpec(temperatureC: interpolateMonthly(event == .sunrise ? n.minC : n.meanC, doy), source: "normals")
            if let p = n.pressureMb { s.pressureMb = p }
            if let h = n.heightM { s.heightM = h }
            if let dew = event == .sunrise ? n.sunriseDewC : n.sunsetDewC, dew.count == 12, dew.allSatisfy({ $0.isFinite }) {
                s.dewPointC = interpolateMonthly(dew, doy)
            }
            return s
        }
    }

    /// Each provider in turn; the first answer that can be real air wins (an answer the guardrails refuse passes on).
    static func chain(_ providers: [AtmosphereProvider?]) -> AtmosphereProvider {
        let list = providers.compactMap { $0 }
        let climateIndex = list.firstIndex { $0.isClimatology }
        return ClosureAtmosphereProvider { date, event, place in
            for (i, p) in list.enumerated() {
                guard let spec = p.atmosphere(on: date, event: event, at: place) else { continue }
                if DataGuard.specProblem(spec) != nil { continue }
                if i != climateIndex {
                    let normal = climateIndex.map { DataGuard.groundTemperature(list[$0].atmosphere(on: date, event: event, at: place)) } ?? .nan
                    if DataGuard.anomalyProblem(spec, date, place, normalC: normal) != nil { continue }
                }
                return spec
            }
            return nil
        }
    }
}

/// `{ start, end, value }`: an hourly value held over its hour (epoch ms).
struct Interval: Sendable {
    var start: Double
    var end: Double
    var value: Double
}
