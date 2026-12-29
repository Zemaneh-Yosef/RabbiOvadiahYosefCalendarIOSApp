import Foundation
import KosherSwift

/// Where a day's visible sunrise or sunset is seen from. `ground`: the height of the ground there, m.
struct NetzPoint: Codable, Sendable, Equatable { let lat, lon, ground: Double }

/// The forecast for the visible sunrise (netz) and sunset (shkiya): along the path from the vantage point each day's is seen from, which
/// can be kilometres from the person. The day's other times keep the air of the person's own place. Everyone in an area has the same
/// points, so the same air; it is stored with the area's horizon. (netz-air.js, netz-points.js)
struct NetzAir: Codable, Sendable {
    /// Which horizon set it is of (`stamp`).
    var horizon: String
    /// The last date looked at (ISO).
    var through: String
    /// By VisibleAirProvider.key; none: it isn't seen that day.
    var points: [String: NetzPoint]
    var fetchedAt: Double
    /// The air, by the same keys.
    var table: ProviderSnapshot

    /// Without what `events` doesn't have.
    func only(_ events: [SolarEvent]) -> NetzAir {
        func wanted(_ key: String) -> Bool { events.contains { key.hasSuffix("|\(VisibleAirProvider.name($0))") } }
        var out = self
        out.points = points.filter { wanted($0.key) }
        out.table = table.filter { wanted($0.key) }
        return out
    }

    /// What tells one horizon set from another: its area, its terrain's version and its points. The website's text (`horizonStamp`), as
    /// our server's answer is compared by it.
    static func stamp(_ h: HorizonSet) -> String {
        func text(_ s: String) -> String { var out = ""; JSONText.quote(s, &out); return out }
        let t = HorizonClient.terrainOf(.object(["terrain": h.terrain ?? .null]))
        let terrain = [("fine", t.fine.map(text) ?? "null"), ("layers", t.layers.map(text) ?? "null"), ("algo", (t.algo ?? 1).compactString),
                       ("base", t.base.map(text) ?? "null"), ("boundary", t.boundary.map(text) ?? "null")]
        let first = h.points.first
        let parts = [h.area.map { text($0.id) } ?? "null", "{" + terrain.map { "\"\($0.0)\":\($0.1)" }.joined(separator: ",") + "}", "\(h.points.count)",
                     first?.lat.compactString ?? "null", first?.lon.compactString ?? "null"]
        return "[\(parts.joined(separator: ","))]"
    }

    typealias Points = (horizon: String, through: String, points: [String: NetzPoint])

    /// Where each date's are seen from: the known ones, and the rest found now, in standard air: the forecast isn't known yet, and
    /// everyone in the area gets the same point whatever they downloaded.
    static func findPoints(_ set: HorizonSet, _ lat: Double, _ lon: Double, _ dates: [PlainDate], known: NetzAir?, events: [SolarEvent]) async -> Points {
        let stamp = stamp(set)
        let kept = known?.horizon == stamp ? known : nil
        let missing = dates.filter { d in kept.map { d.description > $0.through } ?? true }
        let found: [String: NetzPoint] = missing.isEmpty ? [:] : await withCheckedContinuation { done in
            // ray traces, for a second or so: not on the threads the downloads wait on
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: points(set, lat, lon, missing, events)) }
        }
        var out: [String: NetzPoint] = [:]
        for d in dates {
            for ev in events {
                let key = VisibleAirProvider.key(d, ev)
                out[key] = found[key] ?? kept?.points[key]
            }
        }
        return (stamp, dates.last?.description ?? "", out)
    }

    private static func points(_ set: HorizonSet, _ lat: Double, _ lon: Double, _ dates: [PlainDate], _ events: [SolarEvent]) -> [String: NetzPoint] {
        let calc = ROYSPACalculator()
        // days by the place's own noon, as the forecast counts them (OpenMeteoModels.eventTime)
        let hours = Int((lon / 15 + 0.5).rounded(.down))
        let geo = GeoLocation(locationName: "", latitude: lat, longitude: lon, elevation: 0, timeZone: TimeZone(secondsFromGMT: hours * 3600) ?? TimeZone(secondsFromGMT: 0)!)
        calc.configureForLocation(geo)
        var out: [String: NetzPoint] = [:]
        for d in dates {
            for ev in events {
                autoreleasepool {
                    if let p = calc.getVisiblePoint(d.localDate, geo, set, ev, VisibleOptions(inversionCorrection: true)) {
                        out[VisibleAirProvider.key(d, ev)] = NetzPoint(lat: p.lat, lon: p.lon, ground: p.ground)
                    }
                }
            }
        }
        return out
    }

    /// Downloads the air for the dates that have a point; nil: no date has one. `problem`: what is missing from it.
    static func fetch(_ env: DataEnvironment, _ known: Points, events: [SolarEvent], options: OpenMeteoPathAtmosphere.Options) async throws -> (air: NetzAir, problem: Error?)? {
        if known.points.isEmpty { return nil }
        var options = options
        // cells one of them asked for serve the other too
        options.shared = options.shared ?? WeatherCells()
        let fetchedAt = env.now()
        // begun one after another, so that they share their cells in this order
        var loads: [(days: [(key: String, date: PlainDate)], air: Task<OpenMeteoPathAtmosphere, Error>)] = []
        for ev in events {
            var days: [(key: String, date: PlainDate)] = []
            var spots: [AirObserver] = []
            for key in known.points.keys.sorted() where key.hasSuffix("|\(VisibleAirProvider.name(ev))") {
                guard let p = known.points[key], let date = PlainDate(string: String(key.prefix { $0 != "|" })) else { continue }
                days.append((key, date))
                if let i = spots.firstIndex(where: { $0.lat == p.lat && $0.lon == p.lon }) { spots[i].dates!.append(date) } else {
                    spots.append(AirObserver(lat: p.lat, lon: p.lon, groundM: p.ground, dates: [date]))
                }
            }
            if !spots.isEmpty { loads.append((days, OpenMeteoPathAtmosphere.beginSpots(env, spots, ev, options: options))) }
        }
        var table: ProviderSnapshot = [:]
        var problems: [Error] = [], failed = false
        for l in loads {
            do {
                let atm = try await l.air.value
                for (key, date) in l.days { if let spec = atm.ofDay(date) { table[key] = spec } }
                if let e = atm.lastError { problems.append(e) }
            } catch {
                failed = true
                problems.append(error)
            }
        }
        // one of them can do without the other
        if table.isEmpty && failed { throw problems[0] }
        return (NetzAir(horizon: known.horizon, through: known.through, points: known.points, fetchedAt: fetchedAt, table: table), problems.first)
    }
}
