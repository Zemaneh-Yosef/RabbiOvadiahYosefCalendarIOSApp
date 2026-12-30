// SunriseVantage.swift — which vantage point of a horizon set the sunrise is seen from, and its horizon there (the
// website's /horizon-3d view: assets/js/horizon-3d/index.js entryAt / entryAtAny / spotFor / elevationAngle).

import Foundation

public enum SunriseVantage {
    /// Mean Earth radius (m) and standard air's refraction coefficient, as the server picks its horizon points with.
    public static let earthRadiusM = 6371008.8
    public static let kStandard = 0.13

    /// Apparent elevation angle (deg) of a point in standard air: Earth's curvature less refraction's bending.
    public static func elevationAngle(observerM: Double, heightM: Double, distM: Double) -> Double {
        atan2(heightM - observerM - distM * distM * (1 - kStandard) / (2 * earthRadiusM), distM) / DEG
    }

    static func azGap(_ a: Double, _ b: Double) -> Double { abs((a - b + 540).truncatingRemainder(dividingBy: 360) - 180) }

    /// The DEM entry of a spot's horizon nearest an azimuth, if within 1 degree.
    public static func entry(_ spot: HorizonSetPoint, _ event: SolarEvent, azDeg: Double) -> HorizonPoint? {
        let profile = spot.horizon(event) ?? []
        var best: Int? = nil, bestD = Double.infinity
        for i in profile.indices {
            let d = azGap(profile.azimuthDeg(at: i), azDeg)
            // (only one that would be the nearest is made)
            if d < bestD, profile.stored != nil || profile[i].distanceKm != nil { best = i; bestD = d }
        }
        return bestD <= 1 ? best.map { profile[$0] } : nil
    }

    /// The entry nearest an azimuth among both events' horizons (they cover the year's sunrise and sunset directions).
    public static func entryAny(_ spot: HorizonSetPoint, azDeg: Double) -> HorizonPoint? {
        entry(spot, .sunrise, azDeg: azDeg) ?? entry(spot, .sunset, azDeg: azDeg)
    }

    /// The spot of a set that sees lowest at this azimuth (its `wins`); where no spot's range holds it (a gap between
    /// them), of those with a horizon there the one that sees lowest; else the first. nil for an empty set.
    public static func spot(_ set: HorizonSet, _ event: SolarEvent, azDeg az: Double) -> HorizonSetPoint? {
        guard let first = set.points.first else { return nil }
        for p in set.points {
            for w in p.wins?[event.rawValue] ?? [] where w.count >= 2 {
                let (a, b) = (w[0], w[1])
                if a <= b ? az >= a && az <= b : az >= a || az <= b { return p }
            }
        }
        var best = first, lowest = Double.infinity
        for p in set.points {
            guard let e = entry(p, event, azDeg: az), let d = e.distanceKm, let h = e.heightM else { continue }
            let angle = elevationAngle(observerM: p.height, heightM: h, distM: d * 1000)
            if angle < lowest { best = p; lowest = angle }
        }
        return best
    }

    /// The terrain a horizon set was built from, as one file-name-safe key (Android HorizonClient.terrainKeyOf): its
    /// fine and layer versions. The terrain tiles drawn with it are asked for and kept under it. nil when it says neither.
    public static func terrainKey(_ set: HorizonSet?) -> String? {
        guard let t = set?.terrain, case .object = t else { return nil }
        let v = HorizonClient.terrainOf(.object(["terrain": t]))
        if v.fine == nil && v.layers == nil { return nil }
        let raw = "\(v.fine ?? "-")_\(v.layers ?? "-")"
        let safe = String(raw.unicodeScalars.filter { ("A"..."Z").contains($0) || ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-" }
            .map(Character.init).prefix(64))
        return safe.isEmpty ? nil : safe
    }
}
