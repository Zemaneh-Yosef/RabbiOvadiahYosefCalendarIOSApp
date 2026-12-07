// SkyAir.swift — the air the sunrise is seen through, for the drawn sky and the distance haze (the Android app's
// classes/netz/SkyAir.kt, commit efee2b7).

import Foundation

/// The air the sunrise is seen through, as far as the drawn sky (`PhysicalSky`) and the distance haze care: how much haze
/// there is (aerosol optical depth at 550 nm, the haze data's value at the sunrise), how damp the air near the ground is
/// (relative humidity, %) and how warm (C; with the humidity, how much water vapour the light crosses). Any may be missing;
/// missing means typical air (`typical`: the panorama's former fixed haze, and Schaefer's standard 15 C and 40%).
///
/// The air's temperature itself hardly changes the sky's colour. What does is what the air carries: little haze (often
/// cold, dry air after a front) gives a deeper blue high up and a cleaner, more coloured twilight, and lets the far hills
/// stand out; much haze (dust, smoke, pollution held down under an inversion) washes the sky toward white, greys and browns
/// the band at the horizon, mutes the twilight's colours and hides the far hills. Damp air turns that haze white (the
/// particles take up water and scatter all colours alike); in dry air haze is mostly dust and smoke, which are yellow-brown.
///
/// What the haze is made of and how high it reaches change the sky too: dust (coarse, and absorbing blue: a yellowish sky
/// and a whitish, broad glow around the Sun), sea salt (coarse and bright), smoke and city haze (fine: a bluer haze that
/// reddens the low Sun more); haze held in a shallow layer leaves the sky above it clearer than the same haze stirred high.
/// These come from the weather model's air-quality forecast (CAMS: dust, sea salt and the fine share PM2.5 / PM10 near the
/// ground) and its boundary layer (`SkyAirClient`); the ozone layer, which makes the blue hour, from its climatology
/// (`ozoneClimatologyDu`).
///
/// The values are rounded (see `of`) so that a view keyed by them stays the same while the data barely change.
///
/// hazeDepthM: how high the haze is mixed (m). fineShare: PM2.5 / PM10 (0-1). dustShare, seaSaltShare: their shares of
/// PM10 (0-1). ozoneDu: the total ozone (Dobson units).
public struct SkyAir: Hashable, Sendable {
    public var aod: Double?
    public var relativeHumidity: Double?
    public var temperatureC: Double?
    public var hazeDepthM: Double?
    public var fineShare: Double?
    public var dustShare: Double?
    public var seaSaltShare: Double?
    public var ozoneDu: Double?

    public init(aod: Double? = nil, relativeHumidity: Double? = nil, temperatureC: Double? = nil, hazeDepthM: Double? = nil,
                fineShare: Double? = nil, dustShare: Double? = nil, seaSaltShare: Double? = nil, ozoneDu: Double? = nil) {
        self.aod = aod; self.relativeHumidity = relativeHumidity; self.temperatureC = temperatureC; self.hazeDepthM = hazeDepthM
        self.fineShare = fineShare; self.dustShare = dustShare; self.seaSaltShare = seaSaltShare; self.ozoneDu = ozoneDu
    }

    /// The haze's scale height (m): half the depth it is mixed to (an even layer's middle); 1.2 km when unknown.
    public var hazeScaleHeightM: Double {
        hazeDepthM.map { max(Self.minHazeHeightM, min(Self.maxHazeHeightM, $0 / 2)) } ?? Self.typicalHazeHeightM
    }

    /// The haze's Angstrom exponent (how much more it dims blue than red): ~0.3 for coarse dust and sea salt, ~2 for fine
    /// smoke and city haze, from the fine share; 1.3 (continental) when unknown.
    public var angstrom: Double { fineShare.map { max(0.1, min(2.2, 0.2 + 1.8 * $0)) } ?? Self.typicalAngstrom }

    /// How much the haze scatters forward (Henyey-Greenstein g at 550 nm): coarse particles more (0.8), fine less (0.7).
    public var asymmetry: Double { fineShare.map { max(0.6, min(0.85, 0.80 - 0.10 * $0)) } ?? Self.typicalAsymmetry }

    /// The share of light the haze scatters rather than absorbs (single-scattering albedo) at 440 and 670 nm: dust absorbs
    /// blue (0.92 / 0.97, AERONET's Saharan dust), sea salt hardly anything (0.98), the rest as continental haze (0.91 / 0.89).
    public var albedoBlue: Double { mixAlbedo(0.92, 0.98, Self.continentalAlbedoBlue) }
    public var albedoRed: Double { mixAlbedo(0.97, 0.98, Self.continentalAlbedoRed) }

    private func mixAlbedo(_ dust: Double, _ salt: Double, _ rest: Double) -> Double {
        if dustShare == nil && seaSaltShare == nil { return Self.typicalAlbedo }
        let d = max(0, min(1, dustShare ?? 0))
        let s = max(0, min(1 - d, seaSaltShare ?? 0))
        return d * dust + s * salt + (1 - d - s) * rest
    }

    /// The total ozone (Dobson units); 300 when unknown.
    public var ozone: Double { ozoneDu ?? Self.typicalOzoneDu }

    /// How hazy, from -1 (very clean, a quarter of the typical haze or less) through 0 (typical) to 1 (four times the typical
    /// haze or more), on a log scale: the eye judges haze by ratios, and the optical depth spans 0.02 to 2 and more.
    public var haziness: Double { aod.map { max(-1, min(1, log(max($0, 1e-3) / Self.aodTypical) / log(4.0))) } ?? 0 }

    /// How damp, 0 (dry, 40% and below) to 1 (90% and above); 0.5 when unknown, between the dusty and the white haze.
    public var wetness: Double { relativeHumidity.map { max(0, min(1, ($0 - 40) / 50)) } ?? 0.5 }

    /// The extinction of light near the ground (per km): the haze's (its optical depth spread over a layer
    /// `aerosolLayerKm` thick, where most of it is; deeper or shallower with the haze's height) plus the clear air's own
    /// (Rayleigh, 0.0116 / km at 550 nm). Visibility is 3.912 / this (Koschmieder): ~35 km for the typical haze, ~120 km in
    /// very clean air, ~6 km in thick haze.
    public var extinctionPerKm: Double {
        (aod ?? Self.aodTypical) / (Self.aerosolLayerKm * hazeScaleHeightM / Self.typicalHazeHeightM) + Self.rayleighPerKm
    }

    /// Visibility (km), for display or checks.
    public var visibilityKm: Double { 3.912 / extinctionPerKm }

    /// Distance (m) at which the haze over the terrain reaches 63% of `hazeMax`: the typical `typicalHazeScaleM` (the
    /// panorama's former fixed value) scaled by the typical extinction over this air's, so it follows the visibility.
    public var hazeScaleM: Double {
        max(Self.minHazeScaleM, min(Self.maxHazeScaleM, Self.typicalHazeScaleM * Self.typical.extinctionPerKm / extinctionPerKm))
    }

    /// The most the haze covers the farthest terrain: 0.75 typical, 0.6 in very clean air, 0.9 in thick haze.
    public var hazeMax: Double { Self.typicalHazeMax + 0.15 * haziness }

    /// The colour of the haze over the terrain (opaque 0xAARRGGBB): typical blue-grey; in clean air bluer (what little
    /// light the air scatters is the sky's blue); in haze whiter when damp, browner when dry.
    public var hazeColour: UInt32 {
        let t = haziness
        return t <= 0 ? SkyColors.mix(argb: Self.typicalHazeColour, Self.cleanHazeColour, Float(-t))
            : SkyColors.mix(argb: Self.typicalHazeColour, SkyColors.mix(argb: Self.dryHazeColour, Self.wetHazeColour, Float(wetness)), Float(t))
    }

    /// A typical optical depth at 550 nm (the world's average over land is ~0.15): the fixed colour table's air.
    public static let aodTypical = 0.15
    /// The aerosol's layer depth (km): most haze lies in the lowest 1-2 km.
    public static let aerosolLayerKm = 1.5
    public static let rayleighPerKm = 0.0116
    public static let typicalHazeScaleM = 45_000.0
    public static let typicalHazeMax = 0.75
    public static let minHazeScaleM = 6_000.0
    public static let maxHazeScaleM = 200_000.0
    public static let typicalHazeColour: UInt32 = 0xffc4ccd6
    public static let cleanHazeColour: UInt32 = 0xffa8bcda
    public static let dryHazeColour: UInt32 = 0xffcfc3aa
    public static let wetHazeColour: UInt32 = 0xffd8dadd
    public static let typicalHazeHeightM = 1_200.0
    public static let minHazeHeightM = 300.0
    public static let maxHazeHeightM = 3_000.0
    public static let typicalAngstrom = 1.3
    public static let typicalAsymmetry = 0.76
    public static let typicalAlbedo = 0.9
    public static let continentalAlbedoBlue = 0.91
    public static let continentalAlbedoRed = 0.89
    public static let typicalOzoneDu = 300.0

    /// The typical air: the fixed table and haze, unchanged.
    public static let typical = SkyAir()

    /// The air from the haze at the sunrise (aod, nil if unknown) and the weather there (spec, nil if unknown): humidity
    /// from the near-ground air (the lowest level of the first profile along the path), or from its temperature and dew
    /// point. Rounded: aod to steps of ~5%, humidity to 5%, temperature to 1 C, the haze's depth to 100 m, its shares to
    /// 0.05, the ozone to 5 DU.
    public static func of(aod: Double?, spec: AtmosphereSpec?, haze: SkyAirClient.Haze? = nil, ozoneDu: Double? = nil) -> SkyAir {
        let a = aod.flatMap { $0.isFinite && $0 >= 0 ? roundLog($0) : nil }
        let rh = humidityOf(spec).flatMap { $0.isFinite ? roundHalfUp(max(0, min(100, $0)) / 5) * 5 : nil }
        let t = temperatureOf(spec).flatMap { $0.isFinite && $0 > -90 && $0 < 60 ? roundHalfUp($0) : nil }
        func share(_ x: Double?) -> Double? { x.flatMap { $0.isFinite ? roundHalfUp(max(0, min(1, $0)) * 20) / 20 : nil } }
        return SkyAir(aod: a, relativeHumidity: rh, temperatureC: t,
                      hazeDepthM: haze?.depthM.flatMap { $0.isFinite && $0 > 0 ? roundHalfUp($0 / 100) * 100 : nil },
                      fineShare: share(haze?.fineShare), dustShare: share(haze?.dustShare), seaSaltShare: share(haze?.seaSaltShare),
                      ozoneDu: ozoneDu.flatMap { $0.isFinite && $0 > 50 ? roundHalfUp($0 / 5) * 5 : nil })
    }

    /// The total ozone (Dobson units) at a place and day of the year, from its climatology (T. K. van Heuklon, "Estimating
    /// atmospheric ozone for solar radiation models", Solar Energy 22, 1979): ~235 at the equator, more toward the poles,
    /// most in spring, with the planetary waves' pattern in longitude. Within ~10% of the measured monthly means.
    public static func ozoneClimatologyDu(lat latDeg: Double, lon lonDeg: Double, dayOfYear: Int) -> Double {
        let north = latDeg >= 0
        let a = north ? 150.0 : 100.0
        let beta = north ? 1.28 : 1.5
        let c = north ? 40.0 : 30.0
        let f = north ? -30.0 : 152.625
        let h = north ? 3.0 : 2.0
        let i = north ? 20.0 : -75.0
        func sinD(_ x: Double) -> Double { sin(x * DEG) }
        let s = sinD(beta * latDeg)
        return 235 + (a + c * sinD(0.9865 * (Double(dayOfYear) + f)) + 20 * sinD(h * (lonDeg + i))) * s * s
    }

    /// The air's temperature (C) near the ground.
    public static func temperatureOf(_ spec: AtmosphereSpec?) -> Double? {
        guard let spec = spec else { return nil }
        if let path = spec.path { return path.first?.levels.min(by: { $0.h < $1.h })?.t }
        return spec.temperatureC
    }

    /// Relative humidity (%) near the ground, from the given value or from temperature and dew point (Magnus).
    public static func humidityOf(_ spec: AtmosphereSpec?) -> Double? {
        guard let spec = spec else { return nil }
        if let path = spec.path {
            guard let l = path.first?.levels.min(by: { $0.h < $1.h }) else { return nil }
            return l.rh ?? l.td.map { magnusRh(l.t, $0) }
        }
        if let rh = spec.relativeHumidity { return rh }
        guard let t = spec.temperatureC, let td = spec.dewPointC else { return nil }
        return magnusRh(t, td)
    }

    private static func magnusRh(_ tC: Double, _ tdC: Double) -> Double {
        100 * exp(17.625 * tdC / (243.04 + tdC)) / exp(17.625 * tC / (243.04 + tC))
    }

    /// To the nearest step of a 5% ratio (and 0.01 at the least): stable keys, and below what the eye can tell apart.
    private static func roundLog(_ x: Double) -> Double {
        if x < 0.01 { return 0.01 }
        let step = log(1.05)
        return roundHalfUp(exp(roundHalfUp(log(x) / step) * step) * 1000) / 1000
    }
}

/// To the nearest whole number, halves up (Kotlin's roundToInt / Java's Math.round, which the Android app rounds with).
@inline(__always) func roundHalfUp(_ x: Double) -> Double { (x + 0.5).rounded(.down) }
