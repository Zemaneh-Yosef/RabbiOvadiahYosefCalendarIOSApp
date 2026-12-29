import Foundation

/// When the weather models behind a stored forecast have published a newer run, from Open-Meteo's own record of each
/// model's last run (`.../data/<domain>/static/meta.json`: a few hundred bytes, not counted against the quota), so a
/// forecast is downloaded again when a run comes out, not on a fixed timer (model-runs.js).
public enum ModelRuns {
    static let forecastData = "https://api.open-meteo.com/data/"
    static let airQualityData = "https://air-quality-api.open-meteo.com/data/"
    /// A record is read again after this (the run it names is still the newest until then).
    static let recordReuseMs = 5.0 * 60 * 1000
    /// A run later than its schedule: check again this often until it is out.
    static let lateRecheckMs = 10.0 * 60 * 1000
    /// A record whose last run is this many update intervals old (plus a day) has stopped being updated.
    static let staleIntervals = 3.0

    public struct Domain: Hashable, Sendable { public let host: String; public let domain: String }

    static func inBox(_ lat: Double, _ lon: Double, _ s: Double, _ n: Double, _ w: Double, _ e: Double) -> Bool {
        lat >= s && lat <= n && lon >= w && lon <= e
    }

    /// What a combined ("seamless") model is made of at a place, by the names of Open-Meteo's records and of our own copy's.
    static func modelDomains(_ model: String, _ lat: Double, _ lon: Double) -> [String] {
        var names: [String] = []
        if model == "icon_seamless" {
            names.append("dwd_icon")
            if inBox(lat, lon, 29.5, 70.5, -23.5, 62.5) { names.append("dwd_icon_eu") }
            if inBox(lat, lon, 43.18, 58.08, -3.94, 20.34) { names.append("dwd_icon_d2") }
        } else if model == "gem_seamless" {
            names += ["cmc_gem_gdps", "cmc_gem_rdps"]
            if inBox(lat, lon, 39.6, 75, -152, -40.7) { names.append("cmc_gem_hrdps") }
        } else {
            if inBox(lat, lon, 21, 53, -135, -60) { names.append("ncep_hrrr_conus") }
            names += ["ncep_gfs013", "ncep_gfs025"]
        }
        return names
    }

    /// The model domains a place's path forecast comes from: the chosen model's, and GFS's where that model ends (only days past
    /// HRRR's hours then).
    public static func forecastDomains(_ lat: Double, _ lon: Double) -> [Domain] {
        let model = OpenMeteoModels.choose(lat, lon)
        var names = modelDomains(model, lat, lon)
        if model != "gfs_seamless" { names += modelDomains("gfs_seamless", lat, lon).filter { $0 != "ncep_hrrr_conus" } }
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }.map { Domain(host: forecastData, domain: $0) }
    }

    /// The domains of the haze forecast (CAMS through Open-Meteo's air-quality API; CAMS Europe inside its area).
    public static func hazeDomains(_ lat: Double, _ lon: Double) -> [Domain] {
        var out = [Domain(host: airQualityData, domain: "cams_global")]
        if inBox(lat, lon, 30.05, 71.95, -24.95, 44.95) { out.append(Domain(host: airQualityData, domain: "cams_europe")) }
        return out
    }

    public struct State: Equatable, Sendable { public let current: Bool; public let nextCheckAt: Double }
}

/// The memo of meta.json reads (the site's module-level `records`).
actor ModelRunRecords {
    struct Run { let availableAt: Double; let intervalMs: Double }
    private var records: [String: (at: Double, task: Task<Run?, Never>)] = [:]

    func lastRun(_ d: ModelRuns.Domain, env: DataEnvironment) async -> Run? {
        let url = "\(d.host)\(d.domain)/static/meta.json"
        let now = env.now()
        if let hit = records[url], now - hit.at < ModelRuns.recordReuseMs { return await hit.task.value }
        let task = Task<Run?, Never> {
            // our own copy answers this model's forecasts: its run is out when it has reached that copy (one it has fallen behind
            // with is asked of Open-Meteo: that service's runs count then)
            if d.host == ModelRuns.forecastData, let s = await env.openMeteoServerStatus(), let run = s.runs[d.domain], s.isCurrent([d.domain], now: env.now()) {
                return Run(availableAt: run.availableAt, intervalMs: run.intervalMs)
            }
            do {
                let r = try await env.get(url, timeout: 5)
                guard r.ok else { return nil }
                let j = try r.json()
                let availableAt = (j["last_run_availability_time"]?.number ?? .nan) * 1000
                let intervalMs = (j["update_interval_seconds"]?.number ?? .nan) * 1000
                return availableAt.isFinite && intervalMs > 0 ? Run(availableAt: availableAt, intervalMs: intervalMs) : nil
            } catch { return nil }
        }
        records[url] = (now, task)
        return await task.value
    }
}

extension DataEnvironment {
    /// Whether data fetched at `fetchedAt` is still the newest these domains have, and when to look again
    /// (`runState`). `fallbackTtlMs` is the age limit when no record can be read.
    public func runState(_ domains: [ModelRuns.Domain], fetchedAt: Double, fallbackTtlMs: Double) async -> ModelRuns.State {
        let now = self.now()
        var runs: [ModelRunRecords.Run?] = []
        // Promise.all: all asked at once
        await withTaskGroup(of: (Int, ModelRunRecords.Run?).self) { g in
            for (i, d) in domains.enumerated() { g.addTask { (i, await self.modelRuns.lastRun(d, env: self)) } }
            var out = [ModelRunRecords.Run?](repeating: nil, count: domains.count)
            for await (i, r) in g { out[i] = r }
            runs = out
        }
        var current = true, nextCheckAt = Double.infinity, anyRecord = false
        for run in runs {
            guard let run = run else { continue }
            anyRecord = true
            let stale = now - run.availableAt > ModelRuns.staleIntervals * run.intervalMs + 86_400_000
            if stale {
                if now >= fetchedAt + run.intervalMs { current = false }
                nextCheckAt = min(nextCheckAt, fetchedAt + run.intervalMs)
                continue
            }
            if run.availableAt > fetchedAt { current = false }
            let due = run.availableAt + run.intervalMs
            nextCheckAt = min(nextCheckAt, due > now ? due : now + ModelRuns.lateRecheckMs)
        }
        if !anyRecord {
            current = now < fetchedAt + fallbackTtlMs
            nextCheckAt = fetchedAt + fallbackTtlMs
        }
        if !current && nextCheckAt <= now { nextCheckAt = now + ModelRuns.lateRecheckMs }
        return ModelRuns.State(current: current, nextCheckAt: nextCheckAt)
    }
}
