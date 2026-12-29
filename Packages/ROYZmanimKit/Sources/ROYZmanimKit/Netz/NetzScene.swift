// NetzScene.swift — how the Netz countdown frames its picture: where the camera looks (the Android app's NetzActivity),
// which vantage point and terrain it shows (the website's /horizon-3d view, assets/js/horizon-3d/index.js spotFor), and
// where the Sun's disc is drawn against the ridge (NetzActivity's sunOffset).

import Foundation
import KosherSwift

/// The Sun's disc in a panorama's pixels: its centre, horizontal radius and vertical radius (flattened near the horizon).
public struct SunDisc: Hashable, Sendable {
    public var x: Double, y: Double, radius: Double, radiusY: Double
}

public enum NetzScene {
    /// Where the counted sunrise's height sits on the screen, from the top.
    public static let horizonFraction = 0.82
    /// The widest picture rendered (px); it is stretched to the screen (the terrain is soft at this scale anyway).
    public static let maxRenderWidth = 720
    /// Horizontal field of view per unit of aspect ratio: about 14 degrees top to bottom on any screen, so a ridge a few
    /// tenths of a degree high still reads, and the strip below the horizon reaches about 2.5 degrees down.
    public static let baseFovDeg = 14.0
    public static let minFovDeg = 5.0
    public static let maxFovDeg = 60.0
    /// The most the drawn Sun is moved to meet the drawn ridge; more means the picture is not of that horizon.
    public static let maxSunOffsetDeg = 1.0

    /// The vantage point of the place's horizon set the sunrise in this direction is seen from (the website's spotFor).
    public static func vantage(_ set: HorizonSet?, sunriseAzDeg: Double) -> HorizonSetPoint? {
        guard let set = set else { return nil }
        return SunriseVantage.spot(set, .sunrise, azDeg: sunriseAzDeg)
    }

    /// The Sun's true altitude and azimuth (deg) at a moment, seen from a point.
    public static func sun(at date: Date, lat: Double, lon: Double) -> (alt: Double, az: Double) {
        let s = StarNightfall.sunAltAz(date.timeIntervalSince1970 * 1000, lat, lon)
        return (s.0, s.1)
    }

    /// The panorama for a screen of `screenWidth` x `screenHeight` px, aimed at the counted sunrise (`rise`: the Sun's
    /// true altitude and azimuth then), from the vantage point that sees it (else the place itself, its eye on the ground).
    public static func view(lat: Double, lon: Double, set: HorizonSet?, vantage: HorizonSetPoint?, rise: (alt: Double, az: Double),
                            screenWidth: Int, screenHeight: Int, air: SkyAir = .typical) -> PanoramaView {
        let renderW = max(1, min(screenWidth, maxRenderWidth))
        let renderH = max(1, Int(Int64(screenHeight) * Int64(renderW) / Int64(max(1, screenWidth))))
        let aspect = Double(renderW) / Double(renderH)
        return PanoramaView(lat: vantage?.lat ?? lat, lon: vantage?.lon ?? lon, eyeM: vantage?.height,
                            headingDeg: (rise.az * 10).rounded() / 10,
                            centreAltDeg: (SkyColors.apparentAltitude(rise.alt) * 20).rounded() / 20,
                            horizonFraction: horizonFraction,
                            hFovDeg: max(minFovDeg, min(maxFovDeg, baseFovDeg * aspect)),
                            width: renderW, height: renderH,
                            horizon: vantage?.sunrise, terrainKey: SunriseVantage.terrainKey(set), air: air)
    }

    /// Columns of the grid the sky is worked out on (rows: as many as keep the cells square-ish).
    public static let skyColumns = 24

    /// The sky (PhysicalSky) at a moment, seen as a picture of `widthPx` x `heightPx` aimed at `headingDeg` sees it (the
    /// Android app's NetzActivity.drawSky): the Sun and the Moon as seen from `lat`, `lon`, the day's air, the light
    /// pollution (the haze data's sky average) and the eye's height. Worked out on a small grid, to be stretched over the
    /// picture. Builds the air's tables the first time: call it off the main thread.
    public static func sky(at date: Date, lat: Double, lon: Double, timeZone: TimeZone, air: SkyAir, elevationM: Double,
                           lightPollutionBlp: Double?, widthPx: Int, heightPx: Int, headingDeg: Double, centreAltDeg: Double,
                           horizonFraction: Double, fovDeg: Double) -> SkyImage {
        let s = sun(at: date, lat: lat, lon: lon)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let sky = PhysicalSky(sunAltDeg: SkyColors.apparentAltitude(s.alt), sunAzDeg: s.az, air: air, elevationM: elevationM,
                              lightPollutionBlp: lightPollutionBlp, year: calendar.component(.year, from: date),
                              moon: SkyMoon.at(date, lat: lat, lon: lon, heightM: elevationM))
        let w = max(1, widthPx), h = max(1, heightPx)
        let rows = max(skyColumns / 2, min(skyColumns * 3, skyColumns * h / w))
        return sky.render(cols: skyColumns, rows: rows, widthPx: w, heightPx: h, headingDeg: headingDeg,
                          centreAltDeg: centreAltDeg, horizonFraction: horizonFraction, fovDeg: fovDeg)
    }

    /// The Sun's centre below the horizon when the haze is read for a sunrise or sunset.
    public static let sunAtHorizonDepressionDeg = 0.833

    /// The air at a date's sunrise or sunset (the Android app's NetzActivity.airAt): the haze (aerosol optical depth) when
    /// the Sun is at the horizon, what it is made of and how high it is mixed (with the haze data, within the forecast's
    /// days), the near-ground humidity and temperature of the weather the times are computed with, and the ozone (its
    /// climatology, always). Whatever is missing is left typical. Fetches the haze's make-up: call it off the main thread.
    public static func skyAir(context: ROYZmanimContext, lat: Double, lon: Double, date: LocalDate, event: SolarEvent,
                              at instant: Date?, environment: DataEnvironment) async -> SkyAir {
        let day = PlainDate(date)
        let ozone = SkyAir.ozoneClimatologyDu(lat: lat, lon: lon, dayOfYear: day.dayOfYear)
        guard context.atmosphereProvider != nil || context.haze != nil else {
            var air = SkyAir.typical
            air.ozoneDu = SkyAir.of(aod: nil, spec: nil, ozoneDu: ozone).ozoneDu
            return air
        }
        let aod = context.haze.flatMap {
            StarNightfall.hazeOn($0, day, HazeMoment(depressionDeg: sunAtHorizonDepressionDeg, rising: event == .sunrise))?.aod
        }
        let provider = context.atmosphereProvider
        let spec = provider?.visibleAir(on: day, event: event) ?? provider?.atmosphere(on: day, event: event, at: ProviderPlace(latitude: lat, longitude: lon))
        var haze: SkyAirClient.Haze?
        if context.haze != nil, let instant = instant {
            haze = await SkyAirClient.at(environment, lat: lat, lon: lon, instant: instant)
        }
        return SkyAir.of(aod: aod, spec: spec, haze: haze, ozoneDu: ozone)
    }

    /// How far the drawn Sun is moved (deg) so that at the counted sunrise its top (any peak) or bottom (full reveal) is
    /// exactly on the drawn ridge (the Android app's NetzActivity sunOffset): the countdown's sunrise comes from the server's
    /// horizon and the traced air, the picture from the tiles and standard refraction, so they can disagree by a little.
    /// 0 without a terrain sunrise or a drawn ridge toward it.
    public static func sunOffset(in pano: Panorama, rise: (alt: Double, az: Double), kind: SunriseKind, fromTerrain: Bool) -> Double {
        guard fromTerrain, let ridge = pano.skylineAlt(azDeg: rise.az) else { return 0 }
        let centre = kind == .fullReveal ? ridge + SkyColors.sunRadiusDeg : ridge - SkyColors.sunRadiusDeg
        return max(-maxSunOffsetDeg, min(maxSunOffsetDeg, centre - SkyColors.apparentAltitude(rise.alt)))
    }

    /// Where the Sun's disc is drawn at a moment (nil when it is out of sight, at or below -1.5 degrees apparent): seen from
    /// `lat`, `lon` in standard air, moved by `offsetDeg` (sunOffset), as the Android app's NetzActivity draws it.
    public static func sunDisc(at date: Date, in pano: Panorama, lat: Double, lon: Double, offsetDeg: Double) -> SunDisc? {
        let (alt, az) = sun(at: date, lat: lat, lon: lon)
        let app = SkyColors.apparentAltitude(alt) + offsetDeg
        guard app > -1.5, let c = pano.view.project(azDeg: az, altDeg: app) else { return nil }
        let radius = max(5, pano.view.focal * tan(SkyColors.sunRadiusDeg * DEG))
        return SunDisc(x: c.x, y: c.y, radius: radius, radiusY: radius)
    }

    /// Where the counted sunrise comes up over the drawn ridge (px), or nil outside the picture.
    public static func riseMarker(in pano: Panorama, rise: (alt: Double, az: Double)) -> (x: Double, y: Double)? {
        guard let p = pano.view.project(azDeg: rise.az, altDeg: SkyColors.apparentAltitude(rise.alt)),
              p.x >= 0, p.x <= Double(pano.view.width) else { return nil }
        return (p.x, pano.skyline(atX: p.x))
    }
}
