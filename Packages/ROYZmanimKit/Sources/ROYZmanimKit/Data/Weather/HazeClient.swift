import Foundation

/// Haze (aerosol optical depth at 550 nm) for nightfall by the stars, from Open-Meteo's air-quality API (Copernicus
/// CAMS), with NOAA's GEFS-Aerosols (ERDDAP) as the forecast's fallback (open-meteo-haze.js).
enum HazeClient {
    static let aqURL = "https://air-quality-api.open-meteo.com/v1/air-quality"
    static let gefsURL = "https://oceanwatch.aoml.noaa.gov/erddap/griddap/GEFS_Aerosols_bfd8_ee31_ed8b.json"
    static let historyStart = "2022-08-01"

    struct Normals { let series: HazeSeries; let range: [String]; let source: String; let cell: [Double]? }

    /// Optical depths rounded to 0.001, with values no haze can have as gaps.
    static func guardAod(_ vals: [Double?]) -> [Double?] {
        vals.map { v in
            guard let v = v else { return nil }
            guard DataGuard.plausibleAod(v) != nil else { return nil }
            return Double(String(format: "%.3f", v))!
        }
    }

    static func seriesOf(_ j: JSONValue, _ lat: Double, _ lon: Double) throws -> HazeSeries {
        let times = j["hourly"]?["time"]?.numbers ?? [], vals = j["hourly"]?["aerosol_optical_depth"]?.numbers ?? []
        guard times.count >= 2, let t0 = times[0], let t1 = times[1] else { throw DataError.message("Open-Meteo returned no haze") }
        return HazeSeries(lat: lat, lon: lon, t0: t0, step: t1 - t0, aod: guardAod(vals))
    }

    /// CAMS's archive at a place, hourly, August 2022 .. the end of last month.
    static func normals(_ env: DataEnvironment, _ lat: Double, _ lon: Double) async throws -> Normals {
        let today = PlainDate(epochDay: Int((env.now() / 86_400_000).rounded(.down)))
        let end = PlainDate(year: today.year, month: today.month, day: 1).adding(days: -1).description
        let url = "\(aqURL)?latitude=\(String(format: "%.4f", lat))&longitude=\(String(format: "%.4f", lon))"
            + "&hourly=aerosol_optical_depth&start_date=\(historyStart)&end_date=\(end)&timeformat=unixtime&timezone=GMT"
        let j = try await env.openMeteoJSON(url, retries: 1)
        let cell: [Double]? = { if let a = j["latitude"]?.number, let b = j["longitude"]?.number { return [a, b] }; return nil }()
        return Normals(series: try seriesOf(j, lat, lon), range: [historyStart, end], source: "CAMS global via Open-Meteo air-quality API", cell: cell)
    }

    /// CAMS's forecast haze, hourly, yesterday to 7 days ahead.
    static func forecast(_ env: DataEnvironment, _ lat: Double, _ lon: Double, days: Int = 7) async throws -> HazeSeries {
        let url = "\(aqURL)?latitude=\(String(format: "%.4f", lat))&longitude=\(String(format: "%.4f", lon))"
            + "&hourly=aerosol_optical_depth&past_days=1&forecast_days=\(min(7, max(1, days)))&timeformat=unixtime&timezone=GMT"
        return try seriesOf(try await env.openMeteoJSON(url, retries: 1), lat, lon)
    }

    /// NOAA's GEFS-Aerosols forecast (the fallback): the latest run's 3-hourly values at the nearest 0.25 deg point,
    /// interpolated onto an hourly grid.
    static func gefsForecast(_ env: DataEnvironment, _ latitude: Double, _ longitude: Double, retries: Int = 1) async throws -> HazeSeries {
        let lat = (latitude * 4).rounded() / 4
        let lon = (((longitude * 4).rounded() / 4).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let url = "\(gefsURL)?AOTK_entireatmosphere%5B0:1:last%5D%5B(\(lat.compactString))%5D%5B(\(lon.compactString))%5D"
        var attempt = 0
        var j: JSONValue
        while true {
            do {
                let r = try await env.get(url, timeout: 60)
                if !r.ok { throw DataError.message("GEFS-Aerosols request failed (HTTP \(r.status))") }
                j = try r.json()
                break
            } catch {
                if attempt >= retries { throw error }
                try await env.sleep(2 * Double(attempt + 1))
                attempt += 1
            }
        }
        let cols = j["table"]?["columnNames"]?.array?.map { $0.string ?? "" } ?? []
        let rows = j["table"]?["rows"]?.array ?? []
        guard let it = cols.firstIndex(of: "time"), let iv = cols.firstIndex(of: "AOTK_entireatmosphere"), rows.count >= 2 else {
            throw DataError.message("GEFS-Aerosols returned no data")
        }
        var pts: [(Double, Double?)] = rows.compactMap { r in
            guard let ts = r[it]?.string, let t = UTCCalendar.parseInstant(ts) else { return nil }
            return (t / 1000, r[iv]?.number)
        }
        pts = pts.enumerated().sorted { $0.element.0 < $1.element.0 || ($0.element.0 == $1.element.0 && $0.offset < $1.offset) }.map { $0.element }
        guard pts.count >= 2 else { throw DataError.message("GEFS-Aerosols returned no data") }
        let t0 = pts[0].0, t1 = pts[pts.count - 1].0
        var times: [Double] = [], vals: [Double?] = []
        var t = t0, k = 0
        while t <= t1 {
            while k < pts.count - 2 && pts[k + 1].0 <= t { k += 1 }
            let (ta, va) = pts[k], (tb, vb) = pts[k + 1]
            times.append(t)
            if let va = va, let vb = vb { vals.append(va + (vb - va) * (t - ta) / (tb - ta)) } else { vals.append(nil) }
            t += 3600
        }
        return HazeSeries(lat: latitude, lon: longitude, t0: times[0], step: 3600, aod: guardAod(vals))
    }
}
