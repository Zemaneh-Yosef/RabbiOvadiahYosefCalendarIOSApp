// Providers.swift — monthlyClimate and chainProviders of royzmanim-spa-corrections.js, and atmosphereFromSpec
// (the medium the calculator traces for a provider's answer).

import Foundation

let MID_MONTH_DOY: [Double] = [15.5, 45, 74.5, 105, 135.5, 166, 196.5, 227.5, 258, 288.5, 319, 349.5]

/// 12 monthly values (mid-month) interpolated to a day of year, wrapping around the year.
func interpolateMonthly(_ values: [Double], _ doy: Double) -> Double {
    for i in 0..<12 {
        let a = MID_MONTH_DOY[i], b = i < 11 ? MID_MONTH_DOY[i + 1] : MID_MONTH_DOY[0] + 365
        let d = doy < MID_MONTH_DOY[0] ? doy + 365 : doy
        if d >= a && d <= b { return values[i] + (values[(i + 1) % 12] - values[i]) * (d - a) / (b - a) }
    }
    return values[0]
}

/// monthlyClimate(normals): sunrise reads the mean daily minimum, sunset the mean temperature (ChaiTables).
public struct MonthlyClimateProvider: AtmosphereProvider {
    public let normals: ClimateNormals
    public var isClimatology: Bool { true }

    /// Fails (nil) unless minC and meanC have 12 values each, as the JS throws.
    public init?(_ normals: ClimateNormals) {
        guard normals.minC.count == 12, normals.meanC.count == 12 else { return nil }
        self.normals = normals
    }

    public func atmosphere(on date: PlainDate, event: SolarEvent, at place: ProviderPlace?) -> AtmosphereSpec? {
        let doy = Double(date.dayOfYear)
        var spec = AtmosphereSpec.surface(temperatureC: interpolateMonthly(event == .sunrise ? normals.minC : normals.meanC, doy), source: "normals")
        if let p = normals.pressureMb { spec.pressureMb = p }
        if let h = normals.heightM { spec.heightM = h }
        let dew = event == .sunrise ? normals.sunriseDewC : normals.sunsetDewC
        if let dew = dew, dew.count == 12, dew.allSatisfy({ $0.isFinite }) { spec.dewPointC = interpolateMonthly(dew, doy) }
        return spec
    }
}

/// chainProviders(a, b, c): the first answer that can be real air; answers the guard refuses pass to the next.
public struct ChainedAtmosphereProvider: AtmosphereProvider {
    public let providers: [AtmosphereProvider?]

    public init(_ providers: [AtmosphereProvider?]) { self.providers = providers }
    public init(_ providers: AtmosphereProvider?...) { self.providers = providers }

    public func atmosphere(on date: PlainDate, event: SolarEvent, at place: ProviderPlace?) -> AtmosphereSpec? {
        let climateIndex = providers.firstIndex { $0?.isClimatology == true }
        for (i, p) in providers.enumerated() {
            guard let p = p, let spec = p.atmosphere(on: date, event: event, at: place) else { continue }
            if let problem = AtmosphereGuard.specProblem(spec) {
                AtmosphereGuard.report("\(spec.source ?? "provider") for \(date) \(event.rawValue): \(problem)")
                continue
            }
            if i != climateIndex {
                let normal = climateIndex.flatMap { providers[$0] }.map {
                    AtmosphereGuard.groundTemperature($0.atmosphere(on: date, event: event, at: place))
                } ?? .nan
                if let anomaly = AtmosphereGuard.anomalyProblem(spec, month: date.month, place: place, normalC: normal) {
                    AtmosphereGuard.report("\(spec.source ?? "provider") for \(date) \(event.rawValue): \(anomaly)")
                    continue
                }
            }
            return spec
        }
        return nil
    }
}

// MARK: - The medium for a spec

/// Built path media, per (profiles, settings): providers hand back the same profiles for a date / event, and
/// building the columns costs more than the cached traces they feed.
final class PathMediumCache: @unchecked Sendable {
    static let shared = PathMediumCache()
    private struct Key: Hashable { let path: [PathProfile]; let key: String?; let surfaceLayer: Bool; let humidity: Bool; let latBits: UInt64 }
    private let lock = NSLock()
    private var cache = BoundedCache<Key, PathMedium>(limit: 64)

    func medium(_ path: [PathProfile], _ key: String?, _ surfaceLayer: Bool, _ humidity: Bool, _ latitudeDeg: Double) -> PathMedium {
        let k = Key(path: path, key: key, surfaceLayer: surfaceLayer, humidity: humidity, latBits: latitudeDeg.bitPattern)
        lock.lock(); defer { lock.unlock() }
        return cache.get(k) { PathMedium(path, key: key, surfaceLayer: surfaceLayer, humidity: humidity, latitudeDeg: latitudeDeg) }
    }
}

/// Built one-temperature media (cheap to build, but the calculator's trace caches key on the medium).
final class SphericalMediumCache: @unchecked Sendable {
    static let shared = SphericalMediumCache()
    private struct Key: Hashable { let t, p, h, e, lat: UInt64 }
    private let lock = NSLock()
    private var cache = BoundedCache<Key, SphericalMedium>(limit: 128)

    func medium(_ t: Double, _ p: Double, _ h: Double, _ e: Double, _ lat: Double) -> SphericalMedium {
        let k = Key(t: t.bitPattern, p: p.bitPattern, h: h.bitPattern, e: e.bitPattern, lat: lat.bitPattern)
        lock.lock(); defer { lock.unlock() }
        return cache.get(k) { SphericalMedium(Atmosphere(temperatureC: t, pressureMb: p, heightM: h, vapourMb: e, latitudeDeg: lat)) }
    }
}

/// atmosphereFromSpec(heightM, spec, surfaceLayer, humidity, latitudeDeg): ISA at sea level without a spec.
public func atmosphereFromSpec(_ heightM: Double, _ spec: AtmosphereSpec?, surfaceLayer: Bool = false, humidity: Bool = false,
                               latitudeDeg: Double = .nan) -> Medium {
    guard let spec = spec else { return SphericalMediumCache.shared.medium(ISA_T0 - 273.15, 1013.25, 0, 0, .nan) }
    if let path = spec.path {
        return PathMediumCache.shared.medium(path, spec.key, surfaceLayer, humidity, latitudeDeg)
    }
    let h = spec.heightM ?? heightM
    let t = spec.temperatureC ?? .nan
    let e = humidity ? vapourPressureMb(t, spec.dewPointC, spec.relativeHumidity) : 0
    return SphericalMediumCache.shared.medium(t, spec.pressureMb ?? standardPressure(h), h, e.isFinite ? e : 0, latitudeDeg)
}
