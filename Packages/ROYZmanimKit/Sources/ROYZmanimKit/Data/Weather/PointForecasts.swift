import Foundation

/// Monthly temperature normals as the data layer gets them: Open-Meteo's ERA5 archive at the times of sunrise and
/// sunset (`EventNormals`), or the nearest NOAA station's 1991-2020 normals (`StationNormals`). Stored as JSON with the
/// site's field names; `climate` is what the calculator's monthlyClimate reads.
public struct WeatherNormals: Codable, Hashable, Sendable {
    public var minC: [Double]
    public var meanC: [Double]
    public var pressureMb: Double?
    public var heightM: Double?
    public var sunriseDewC: [Double]?
    public var sunsetDewC: [Double]?
    // ERA5 (Open-Meteo archive)
    public var sunriseC: [Double]?
    public var sunsetC: [Double]?
    public var years: [Int]?
    public var source: String?
    /// The centre of the reanalysis cell the archive answered from [lat, lon].
    public var cell: [Double]?
    // NOAA station
    public var station: String?
    public var name: String?
    public var latitude: Double?
    public var longitude: Double?
    public var distanceKm: Double?

    public var climate: ClimateNormals {
        ClimateNormals(minC: minC, meanC: meanC, pressureMb: pressureMb, heightM: heightM, sunriseDewC: sunriseDewC, sunsetDewC: sunsetDewC)
    }
}

/// Single-point forecasts and normals (open-meteo-atmosphere.js, nws-atmosphere.js).
enum PointForecasts {
    static let openMeteoForecastURL = "https://api.open-meteo.com/v1/forecast"
    static let openMeteoArchiveURL = "https://archive-api.open-meteo.com/v1/archive"
    static let nwsBase = "https://api.weather.gov"
    static let nceiData = "https://www.ncei.noaa.gov/access/services/data/v1"
    static let nceiSearch = "https://www.ncei.noaa.gov/access/services/search/v1/data"

    /// Hourly values (unix seconds) to intervals centred on each hour.
    static func hourlySeries(_ times: [Double?], _ values: [Double?]) -> [Interval] {
        var out: [Interval] = []
        out.reserveCapacity(times.count)
        for i in 0..<times.count {
            guard i < values.count, let v = values[i], v.isFinite, let ts = times[i] else { continue }
            let t = ts * 1000
            out.append(Interval(start: t - 1_800_000, end: t + 1_800_000, value: v))
        }
        return out
    }

    /// Temperature at time t, interpolated linearly between interval midpoints; NaN outside the series.
    static func temperatureAt(_ series: [Interval], _ t: Double) -> Double {
        guard let first = series.first, let last = series.last, t >= first.start, t <= last.end else { return .nan }
        let mid: (Interval) -> Double = { ($0.start + $0.end) / 2 }
        if t <= mid(first) { return first.value }
        // the first pair of midpoints with a <= t <= b, as the JS's scan finds it: the smallest j >= 1 with mid(j) >= t
        // (midpoints rise with the series), then i = j - 1
        var lo = 1, hi = series.count
        while lo < hi {
            let m = (lo + hi) / 2
            if mid(series[m]) >= t { hi = m } else { lo = m + 1 }
        }
        if lo < series.count {
            let i = lo - 1
            let a = mid(series[i]), b = mid(series[i + 1])
            if t >= a && t <= b { return series[i].value + (series[i + 1].value - series[i].value) * (t - a) / (b - a) }
        }
        return last.value
    }

    /// Rough time of sunrise / sunset (epoch ms), good to well under an hour (`approximateEventTime`).
    static func approximateEventTime(_ y: Int, _ m: Int, _ d: Int, _ lat: Double, _ lon: Double, _ event: SolarEvent) -> Double {
        let deg = Double.pi / 180
        let day0 = UTCCalendar.epochMs(y, m, d)
        let n = (day0 - UTCCalendar.epochMs(2000, 1, 1, 12)) / 86_400_000 + 0.0008 - lon / 360 + 0.5
        let M = (357.5291 + 0.98560028 * n).truncatingRemainder(dividingBy: 360)
        let C = 1.9148 * sin(M * deg) + 0.02 * sin(2 * M * deg)
        let L = (M + C + 180 + 102.9372).truncatingRemainder(dividingBy: 360)
        let noonJ = 2451545 + n + 0.0053 * sin(M * deg) - 0.0069 * sin(2 * L * deg)
        let dec = asin(sin(L * deg) * sin(23.44 * deg))
        let cosH = (sin(-0.833 * deg) - sin(lat * deg) * sin(dec)) / (cos(lat * deg) * cos(dec))
        let H = acos(max(-1, min(1, cosH))) / deg
        let J = noonJ + (event == .sunrise ? -H : H) / 360
        return (J - 2440587.5) * 86_400_000
    }

    // ── Open-Meteo, one point ──

    /// The forecast at the observer: hourly 2 m temperature and surface pressure for 16 days (plus yesterday).
    struct SingleForecast {
        var temps: [Interval], press: [Interval], dews: [Interval]
        var elevationM: Double?
        let lat: Double, lon: Double

        func spec(_ date: PlainDate, _ event: SolarEvent, _ place: ProviderPlace?) -> AtmosphereSpec? {
            let t = approximateEventTime(date.year, date.month, date.day, place?.latitude ?? lat, place?.longitude ?? lon, event)
            let temperatureC = temperatureAt(temps, t)
            guard temperatureC.isFinite else { return nil }
            var s = AtmosphereSpec(temperatureC: temperatureC, source: "forecast")
            if !dews.isEmpty { let td = temperatureAt(dews, t); if td.isFinite { s.dewPointC = td } }
            if let e = elevationM {
                s.heightM = e
                let p = temperatureAt(press, t)
                if p.isFinite { s.pressureMb = p }
            }
            return s
        }
    }

    static func openMeteoForecast(_ env: DataEnvironment, _ lat: Double, _ lon: Double, humidity: Bool, timeout: TimeInterval) async throws -> SingleForecast {
        let url = "\(openMeteoForecastURL)?latitude=\(String(format: "%.4f", lat))&longitude=\(String(format: "%.4f", lon))"
            + "&hourly=temperature_2m,surface_pressure\(humidity ? ",dew_point_2m" : "")&past_days=1&forecast_days=16&timeformat=unixtime&timezone=GMT"
        let j = try await env.openMeteoJSON(url, timeout: timeout)
        guard let h = j["hourly"], let time = h["time"]?.array, !time.isEmpty else { throw DataError.message("Open-Meteo returned no hourly data") }
        if let u = j["hourly_units"]?["temperature_2m"]?.string, !(u.contains("°C") || u.hasSuffix("C")) {
            throw DataError.message("unexpected temperature unit \(u)")
        }
        let times = h["time"]!.numbers
        let temps = DataGuard.cleanSeries(hourlySeries(times, h["temperature_2m"]?.numbers ?? []), .temperature, source: "Open-Meteo forecast")
        let press = DataGuard.cleanSeries(hourlySeries(times, h["surface_pressure"]?.numbers ?? []), .pressure, source: "Open-Meteo forecast")
        let dews = humidity ? DataGuard.cleanSeries(hourlySeries(times, h["dew_point_2m"]?.numbers ?? []), .dew, source: "Open-Meteo forecast") : []
        if temps.isEmpty { throw DataError.message("Open-Meteo returned no temperatures") }
        return SingleForecast(temps: temps, press: press, dews: dews, elevationM: j["elevation"]?.number, lat: lat, lon: lon)
    }

    /// Monthly normals at the times of sunrise and sunset, from ERA5 via Open-Meteo's archive (`fetchOpenMeteoNormals`).
    static func openMeteoNormals(_ env: DataEnvironment, _ lat: Double, _ lon: Double, humidity: Bool, years: Int = 5, timeout: TimeInterval = 20) async throws -> WeatherNormals {
        let nowYear = PlainDate(epochDay: Int((env.now() / 86_400_000).rounded(.down))).year
        let endYear = nowYear - 1
        let startYear = endYear - years + 1
        let url = "\(openMeteoArchiveURL)?latitude=\(String(format: "%.4f", lat))&longitude=\(String(format: "%.4f", lon))"
            + "&start_date=\(startYear)-01-01&end_date=\(endYear)-12-31&hourly=temperature_2m\(humidity ? ",dew_point_2m" : "")&timeformat=unixtime&timezone=GMT"
        let j = try await env.openMeteoJSON(url, timeout: timeout)
        let times = j["hourly"]?["time"]?.numbers ?? []
        let series = DataGuard.cleanSeries(hourlySeries(times, j["hourly"]?["temperature_2m"]?.numbers ?? []), .temperature, source: "Open-Meteo archive")
        if series.count < 24 * 300 { throw DataError.message("Open-Meteo archive returned too little data") }
        // the event times are the same for both series: computed once
        var eventTimes: [(Int, SolarEvent, Double)] = []
        for y in startYear...endYear {
            for m in 1...12 {
                let days = PlainDate(year: y, month: m, day: 1).daysInMonth
                for d in 1...days {
                    for ev in [SolarEvent.sunrise, .sunset] { eventTimes.append((m - 1, ev, approximateEventTime(y, m, d, lat, lon, ev))) }
                }
            }
        }
        func monthly(_ s: [Interval]) -> (sunrise: [Double], sunset: [Double]) {
            var sum: [SolarEvent: [Double]] = [.sunrise: Array(repeating: 0, count: 12), .sunset: Array(repeating: 0, count: 12)]
            var n: [SolarEvent: [Int]] = [.sunrise: Array(repeating: 0, count: 12), .sunset: Array(repeating: 0, count: 12)]
            for (m, ev, t) in eventTimes {
                let v = temperatureAt(s, t)
                if v.isFinite { sum[ev]![m] += v; n[ev]![m] += 1 }
            }
            func avg(_ ev: SolarEvent) -> [Double] {
                (0..<12).map { i in n[ev]![i] > 0 ? Double(String(format: "%.2f", sum[ev]![i] / Double(n[ev]![i])))! : .nan }
            }
            return (avg(.sunrise), avg(.sunset))
        }
        let temp = monthly(series)
        if (temp.sunrise + temp.sunset).contains(where: { !$0.isFinite }) { throw DataError.message("Open-Meteo archive has gaps for some months") }
        var out = WeatherNormals(minC: temp.sunrise, meanC: temp.sunset, heightM: j["elevation"]?.number ?? 0,
                                 sunriseC: temp.sunrise, sunsetC: temp.sunset, years: [startYear, endYear],
                                 source: "Open-Meteo archive (ECMWF ERA5)")
        if let la = j["latitude"]?.number, let lo = j["longitude"]?.number { out.cell = [la, lo] }
        if humidity {
            let dew = monthly(DataGuard.cleanSeries(hourlySeries(times, j["hourly"]?["dew_point_2m"]?.numbers ?? []), .dew, source: "Open-Meteo archive"))
            if (dew.sunrise + dew.sunset).allSatisfy({ $0.isFinite }) { out.sunriseDewC = dew.sunrise; out.sunsetDewC = dew.sunset }
        }
        return out
    }

    // ── NWS (US) ──

    static func durationMs(_ d: String) throws -> Double {
        let re = try NSRegularExpression(pattern: "^P(?:(\\d+)D)?(?:T(?:(\\d+)H)?(?:(\\d+)M)?(?:(\\d+)S)?)?$")
        guard let m = re.firstMatch(in: d, range: NSRange(d.startIndex..., in: d)) else { throw DataError.message("Unrecognised ISO 8601 duration: \(d)") }
        func g(_ i: Int) -> Double { Range(m.range(at: i), in: d).flatMap { Double(d[$0]) } ?? 0 }
        return (((g(1) * 24 + g(2)) * 60 + g(3)) * 60 + g(4)) * 1000
    }

    static func parseTemperatureLayer(_ layer: JSONValue?) -> [Interval] {
        guard let values = layer?["values"]?.array else { return [] }
        let f = (layer?["uom"]?.string ?? "").range(of: "degF", options: .caseInsensitive) != nil
        var series: [Interval] = []
        for v in values {
            guard let value = v["value"]?.number, let vt = v["validTime"]?.string else { continue }
            let parts = vt.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2, let start = UTCCalendar.parseInstant(parts[0]), let dur = try? durationMs(parts[1]) else { continue }
            let end = start + dur
            guard end > start else { continue }
            series.append(Interval(start: start, end: end, value: f ? (value - 32) * 5 / 9 : value))
        }
        // stable sort by start
        series = series.enumerated().sorted { $0.element.start < $1.element.start || ($0.element.start == $1.element.start && $0.offset < $1.offset) }.map { $0.element }
        return DataGuard.cleanSeries(series, .temperature, source: "NWS forecast")
    }

    struct NwsForecast {
        var series: [Interval]
        var gridElevationM: Double?
        let lat: Double, lon: Double
        func spec(_ date: PlainDate, _ event: SolarEvent, _ place: ProviderPlace?) -> AtmosphereSpec? {
            let t = approximateEventTime(date.year, date.month, date.day, place?.latitude ?? lat, place?.longitude ?? lon, event)
            let temperatureC = temperatureAt(series, t)
            guard temperatureC.isFinite else { return nil }
            return AtmosphereSpec(temperatureC: temperatureC, heightM: gridElevationM, source: "forecast")
        }
    }

    static func nwsForecast(_ env: DataEnvironment, _ latitude: Double, _ longitude: Double, timeout: TimeInterval) async throws -> NwsForecast {
        let headers = ["Accept": "application/geo+json", "User-Agent": env.userAgent]
        func get(_ url: String) async throws -> JSONValue {
            let r = try await env.get(url, headers: headers, timeout: timeout)
            if !r.ok { throw DataError.message("NWS request failed (\(r.status)) for \(url)") }
            return try r.json()
        }
        // NWS rejects more than 4 decimals
        let lat = Double(String(format: "%.4f", latitude))!, lon = Double(String(format: "%.4f", longitude))!
        let point = try await get("\(nwsBase)/points/\(lat.compactString),\(lon.compactString)")
        guard let gridUrl = point["properties"]?["forecastGridData"]?.string, !gridUrl.isEmpty else {
            throw DataError.message("NWS has no forecast grid for this location (US only)")
        }
        let grid = try await get(gridUrl)
        let series = parseTemperatureLayer(grid["properties"]?["temperature"])
        if series.isEmpty { throw DataError.message("NWS grid returned no temperature data") }
        var elev: Double? = nil
        if let e = grid["properties"]?["elevation"], let v = e["value"]?.number {
            elev = (e["unitCode"]?.string ?? "").range(of: "ft", options: .caseInsensitive) != nil ? v * 0.3048 : v
        }
        return NwsForecast(series: series, gridElevationM: elev, lat: lat, lon: lon)
    }

    // ── NOAA station normals (US fallback) ──

    static func distanceKm(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = Double.pi / 180
        let a = pow(sin((lat2 - lat1) * r / 2), 2) + cos(lat1 * r) * cos(lat2 * r) * pow(sin((lon2 - lon1) * r / 2), 2)
        return 12742 * asin(sqrt(a))
    }

    static func stationNormals(_ env: DataEnvironment, _ id: String, timeout: TimeInterval) async throws -> WeatherNormals? {
        let enc = id.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")) ?? id
        let url = "\(nceiData)?dataset=normals-monthly-1991-2020&stations=\(enc)"
            + "&dataTypes=MLY-TMIN-NORMAL,MLY-TAVG-NORMAL&format=json&includeStationName=true&includeStationLocation=1"
        let r = try await env.get(url, timeout: timeout)
        if !r.ok { throw DataError.message("NCEI request failed (\(r.status))") }
        let rows = try r.json().array ?? []
        func f2c(_ s: String?) -> Double {
            guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty, let v = Double(s) else { return .nan }
            return (v - 32) * 5 / 9
        }
        var minC = Array(repeating: Double.nan, count: 12), meanC = minC
        for row in rows {
            guard let m = row["DATE"]?.string.flatMap({ Int($0.prefix { $0.isNumber }) }), m >= 1, m <= 12 else { continue }
            minC[m - 1] = f2c(row["MLY-TMIN-NORMAL"]?.string); meanC[m - 1] = f2c(row["MLY-TAVG-NORMAL"]?.string)
        }
        if rows.isEmpty || (minC + meanC).contains(where: { !$0.isFinite }) { return nil }
        let first = rows[0]
        return WeatherNormals(minC: minC, meanC: meanC, heightM: first["ELEVATION"]?.string.flatMap(Double.init),
                              station: id, name: (first["NAME"]?.string ?? "").trimmingCharacters(in: .whitespaces),
                              latitude: first["LATITUDE"]?.string.flatMap(Double.init), longitude: first["LONGITUDE"]?.string.flatMap(Double.init))
    }

    /// Normals from the nearest NOAA station with temperature normals (`fetchNearestNormals`).
    static func nearestNormals(_ env: DataEnvironment, _ latitude: Double, _ longitude: Double, timeout: TimeInterval = 60) async throws -> WeatherNormals {
        let d = 0.5
        let bbox = [latitude + d, longitude - d, latitude - d, longitude + d].map { String(format: "%.4f", $0) }.joined(separator: ",")
        let r = try await env.get("\(nceiSearch)?dataset=normals-monthly-1991-2020&bbox=\(bbox)&limit=1000", timeout: timeout)
        if !r.ok { throw DataError.message("NCEI station search failed (\(r.status))") }
        let json = try r.json()
        struct C { let id: String; let lat: Double; let lon: Double; let km: Double }
        var cands: [C] = []
        for x in json["results"]?.array ?? [] {
            let name = x["name"]?.string ?? ""
            let id = name.replacingOccurrences(of: "\\.csv$", with: "", options: [.regularExpression, .caseInsensitive])
            guard !id.isEmpty, let lon = x["centroid"]?[0]?.number, let lat = x["centroid"]?[1]?.number else { continue }
            cands.append(C(id: id, lat: lat, lon: lon, km: distanceKm(latitude, longitude, lat, lon)))
        }
        cands = cands.enumerated().sorted { $0.element.km < $1.element.km || ($0.element.km == $1.element.km && $0.offset < $1.offset) }.map { $0.element }
        for c in cands.prefix(8) {
            if var n = try await stationNormals(env, c.id, timeout: timeout) { n.distanceKm = c.km; return n }
        }
        throw DataError.message("No station with temperature normals nearby; widen searchRadiusDeg")
    }
}
