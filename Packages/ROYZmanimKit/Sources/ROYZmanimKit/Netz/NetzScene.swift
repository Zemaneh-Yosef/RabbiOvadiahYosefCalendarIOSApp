// NetzScene.swift — how the Netz countdown frames its picture: where the camera looks (the Android app's NetzActivity),
// which vantage point and terrain it shows, and where the Sun's disc is drawn against the ridge (the website's
// /horizon-3d view, assets/js/horizon-3d/index.js spotFor / sunAt / placeSun).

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
                            screenWidth: Int, screenHeight: Int) -> PanoramaView {
        let renderW = max(1, min(screenWidth, maxRenderWidth))
        let renderH = max(1, Int(Int64(screenHeight) * Int64(renderW) / Int64(max(1, screenWidth))))
        let aspect = Double(renderW) / Double(renderH)
        return PanoramaView(lat: vantage?.lat ?? lat, lon: vantage?.lon ?? lon, eyeM: vantage?.height,
                            headingDeg: (rise.az * 10).rounded() / 10,
                            centreAltDeg: (SkyColors.apparentAltitude(rise.alt) * 20).rounded() / 20,
                            horizonFraction: horizonFraction,
                            hFovDeg: max(minFovDeg, min(maxFovDeg, baseFovDeg * aspect)),
                            width: renderW, height: renderH,
                            horizon: vantage?.sunrise, terrainKey: SunriseVantage.terrainKey(set))
    }

    /// The air the calendar computes the vantage point's visible sunrise in (the website's airFor: the calculator's
    /// getRefractionFor, that day's weather along the path where there is some, else its standard model), tabled for the
    /// Sun's directions around the counted sunrise (`aroundAzDeg`). Ray traces and the calculator's lock: call it off the
    /// main thread, once per date and vantage point.
    public static func air(context: ROYZmanimContext, geoLocation: GeoLocation, vantage: HorizonSetPoint, date: LocalDate,
                           aroundAzDeg: Double) -> NetzAir {
        let calc = context.calculator(for: geoLocation)
        let spot = GeoLocation(locationName: "", latitude: vantage.lat, longitude: vantage.lon, elevation: max(0, vantage.height),
                               timeZone: geoLocation.getTimeZone())
        let view = calc.getRefractionFor(date, spot, .sunrise, ObserverHeight(heightM: vantage.height, groundM: vantage.ground))
        return NetzAir(view, vantage: vantage, aroundAzDeg: aroundAzDeg)
    }

    /// Where the Sun's disc is drawn at a moment (nil when it is out of sight, below -1.5 degrees apparent): where it is
    /// seen (refraction included, the lower edge lifted more than the upper), lowered by what the picture leaves out of
    /// the ridge behind it (that ridge's elevation in the calendar's `air` less the standard-air angle it is drawn at), so
    /// it clears the drawn ridge at the calendar's time. The ridge: the vantage point's server horizon there. Elsewhere,
    /// or without `air`, the drawn ridge's standard air is taken as the calendar's (the website measures the drawn
    /// terrain there; the drawn ridge already has standard air in it, and the calendar's isn't tabled that far out).
    public static func sunDisc(at date: Date, in pano: Panorama, vantage: HorizonSetPoint?, air: NetzAir?) -> SunDisc? {
        let v = pano.view, r0 = SkyColors.sunRadiusDeg
        let (alt, az) = sun(at: date, lat: v.lat, lon: v.lon)
        let seen: (Double) -> Double = { h in air?.apparent(h) ?? h + SkyColors.refractionTrue(max(h, -1)) }
        let app = alt <= -1.5 ? alt : seen(alt)
        if app < -1.5 { return nil }
        let top = alt <= -1.5 ? alt + r0 : seen(alt + r0), bottom = alt <= -1.5 ? alt - r0 : seen(alt - r0)
        var offset = 0.0
        if let e = vantage.flatMap({ SunriseVantage.entryAny($0, azDeg: az) }), let d = e.distanceKm, let h = e.heightM,
           let seenRidge = air?.elevation(of: e) {
            let o = seenRidge - SunriseVantage.elevationAngle(observerM: pano.eyeM, heightM: h, distM: d * 1000)
            if o.isFinite { offset = max(-maxSunOffsetDeg, min(maxSunOffsetDeg, o)) }
        }
        guard let c = v.project(azDeg: az, altDeg: (top + bottom) / 2 - offset) else { return nil }
        let radius = max(5, v.focal * tan(r0 * DEG))
        return SunDisc(x: c.x, y: c.y, radius: radius, radiusY: radius * max(0.5, (top - bottom) / 2 / r0))
    }

    /// Where the counted sunrise comes up over the drawn ridge (px), or nil outside the picture.
    public static func riseMarker(in pano: Panorama, rise: (alt: Double, az: Double)) -> (x: Double, y: Double)? {
        guard let p = pano.view.project(azDeg: rise.az, altDeg: SkyColors.apparentAltitude(rise.alt)),
              p.x >= 0, p.x <= Double(pano.view.width) else { return nil }
        return (p.x, pano.skyline(atX: p.x))
    }
}

/// The calendar's air for the Sun's disc, tabled off the main thread (the calculator ray traces under a lock the visible
/// sunrise may hold for a while): where a true altitude is seen, and the elevation of the vantage point's horizon entries.
public struct NetzAir: Sendable {
    static let fromDeg = -1.5, stepDeg = 0.05, count = 231         // -1.5 to 10 degrees
    let apparentTable: [Double]
    let ridge: [Double: Double]

    /// Samples `view`; the horizon entries of `vantage` within `spanDeg` of `aroundAzDeg` (in either event's horizon).
    public init(_ view: RefractionView, vantage: HorizonSetPoint?, aroundAzDeg: Double, spanDeg: Double = 6) {
        apparentTable = (0..<Self.count).map { view.apparentOf(Self.fromDeg + Double($0) * Self.stepDeg) }
        var r: [Double: Double] = [:]
        for e in (vantage?.sunrise ?? []) + (vantage?.sunset ?? []) where SunriseVantage.azGap(e.azimuthDeg, aroundAzDeg) <= spanDeg {
            guard let d = e.distanceKm, let h = e.heightM, r[e.azimuthDeg] == nil else { continue }
            let v = view.elevationOf(h, d * 1000)
            if v.isFinite { r[e.azimuthDeg] = v }
        }
        ridge = r
    }

    /// Where a true altitude (deg) is seen; nil outside the table.
    public func apparent(_ trueDeg: Double) -> Double? {
        let t = (trueDeg - Self.fromDeg) / Self.stepDeg
        guard t >= 0, t <= Double(Self.count - 1) else { return nil }
        let i = min(Self.count - 2, Int(t)), f = t - Double(i)
        return apparentTable[i] + (apparentTable[i + 1] - apparentTable[i]) * f
    }

    /// The apparent elevation (deg) of a horizon entry in this air; nil where it wasn't tabled.
    public func elevation(of entry: HorizonPoint) -> Double? { ridge[entry.azimuthDeg] }
}
