// SunsetAir.swift — sunset-air.js: the statistical (MOS) correction of the lowest 200 m of weather-model air at sunset.
// The data layer applies it to sunset path columns from a model that has coefficients.

import Foundation

public enum SunsetAir {
    /// Heights above the model's ground (m) the correction sets.
    public static let heightsM: [Double] = [25, 50, 100, 200]

    /// a (K), b per height in heightsM, by model.
    public static let coefficients: [String: [(Double, Double)]] = [
        "gfs": [(-0.0912, 0.2659), (-0.2151, 0.2745), (-0.4609, 0.2952), (-0.7808, 0.4320)],
        "hrrr": [(-0.0852, 0.1820), (-0.1953, 0.2460), (-0.4746, 0.2834), (-0.9834, 0.3164)],
        "gem": [(0.1108, 0.2327), (0.0916, 0.3088), (0.0216, 0.3605), (0.0511, 0.5056)],
        "icon": [(0.0029, 0.4891), (-0.0435, 0.6260), (-0.1806, 0.7552), (0, 1)],
    ]

    static let G0 = 9.80665, R_DRY = 287.05
    static let NEAR_LEVEL_GAP_M = 15.0

    static func interp(_ zs: [Double], _ ts: [Double], _ z: Double) -> Double {
        if z <= zs[0] { return ts[0] }
        for i in 0..<(zs.count - 1) where z <= zs[i + 1] { return ts[i] + (ts[i + 1] - ts[i]) * (z - zs[i]) / (zs[i + 1] - zs[i]) }
        return .nan
    }

    /// One column corrected; unchanged when the model has no coefficients, the column is over water, or its levels do
    /// not reach 200 m above the ground. The lowest level must be the 2 m air. `waterShare`: how much of the column the model has as
    /// water, 0 to 1 (default: all or none, as `water` says); only the share of land is corrected.
    public static func correctColumn(_ prof: PathProfile, model: String, waterShare: Double? = nil) -> PathProfile {
        let share = waterShare ?? (prof.water == true ? 1 : 0)
        guard let coef = coefficients[model], share < 1 else { return prof }
        let levels = prof.levels.enumerated().sorted { $0.element.h != $1.element.h ? $0.element.h < $1.element.h : $0.offset < $1.offset }.map { $0.element }
        if levels.count < 2 { return prof }
        let l0 = levels[0], ground = l0.h - 2
        let zs = levels.map { $0.h - ground }, ts = levels.map { $0.t }
        let top = heightsM[heightsM.count - 1]
        if zs[zs.count - 1] < top + 2 { return prof }
        // the corrected air: heights above the ground, and temperatures
        var landZ = [2.0], landT = [l0.t]
        for (k, h) in heightsM.enumerated() {
            let rise = interp(zs, ts, h + 2) - l0.t
            landZ.append(2 + h)
            landT.append(l0.t + coef[k].0 + coef[k].1 * rise)
        }
        var heights = Array(landZ.dropFirst())
        if share > 0 {
            // the model's own levels in between bend its share of the column
            for z in zs where z > 2 && z < top + 2 && !heights.contains(z) { heights.append(z) }
            heights.sort()
        }
        var out = [l0]
        for above in heights {
            let t: Double
            if share > 0 {
                let land = interp(landZ, landT, above)
                t = land + share * (interp(zs, ts, above) - land)
            } else { t = landT[landZ.firstIndex(of: above)!] }
            let z = ground + above, prev = out[out.count - 1]
            let p = prev.p * exp(-G0 * (z - prev.h) / (R_DRY * ((t + prev.t) / 2 + 273.15)))
            out.append(ProfileLevel(h: z, t: t, p: p))
        }
        for l in levels where l.h - (ground + 2 + top) > NEAR_LEVEL_GAP_M { out.append(l) }
        var r = prof
        r.levels = out
        return r
    }

    /// A sunset path corrected column by column. `waterShares`: each column's.
    public static func correctPath(_ path: [PathProfile], model: String, waterShares: [Double]? = nil) -> [PathProfile] {
        path.enumerated().map { correctColumn($1, model: model, waterShare: waterShares?[$0]) }
    }
}
