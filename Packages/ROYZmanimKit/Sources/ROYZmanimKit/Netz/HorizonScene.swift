// HorizonScene.swift — the horizon view's calculations (the Android app's activities/HorizonViewActivity.kt, commit efee2b7,
// the phone adaptation of the website's /horizon-3d page): which vantage point and server horizon a direction belongs to,
// the calendar's own air and thresholds for it, and where the Sun is drawn against the drawn ridge (one anchor for the day).

import Foundation
import KosherSwift

public enum HorizonScene {
    /// Where the horizon sits in the picture, from the top.
    public static let horizonFraction = 0.72
    /// About this many degrees top to bottom: wider than the Netz screen's 14, so the Sun stays in the picture longer.
    public static let verticalFovDeg = 20.0
    /// The narrowest the unzoomed view gets (a tall picture), and the narrowest and widest pinching goes.
    public static let minBaseFovDeg = 10.0
    public static let minFovDeg = 1.0
    public static let maxFovDeg = 90.0
    /// The heights the eye can be raised by above the vantage point (m).
    public static let eyeStepsM: [Double] = [0, 2, 10, 50, 100]
    /// The compass's tick spacings (deg): the finest that leaves at most 12 ticks across is used.
    public static let compassTicks: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30]
    /// How long the view keeps still before the terrain is drawn for it (s).
    public static let settleS = 0.4
    /// The share of the view the picture may be moved by before it is drawn again at once (else once the view keeps still).
    public static let resettleShare = 0.18
    /// The picture's margin each side, as a share of the view's width.
    public static let pictureMargin = 0.2
    /// Where a high Sun followed is kept: this share of the picture's height above the horizon's row.
    public static let followSunAbove = 0.42
    /// How far the nearest server horizon point may be from a direction for the server to count as covering it.
    public static let maxGapDeg = 0.5
    /// The widest gap between server points the visible times interpolate across (their maxGapDeg).
    public static let maxInterpolationGapDeg = 10.0
    /// The widest gap the visible times over a horizon set find a threshold across (the calculator's maxGapDeg for sets).
    public static let setGapDeg = 0.5
    /// A picture's ridge this far from the server's toward the Sun is shown as a warning.
    public static let drawnRidgeWarnDeg = 0.1
    /// The Sun is moved by all of the day's anchor up to this far above the ridge, by none of it from the next.
    public static let sunBendFullToDeg = 1.0
    public static let sunBendFadeToDeg = 4.0
    /// At most this much (as the Netz screen bounds its own offset).
    public static let maxSunBendDeg = 3.0
    /// The sky is drawn for every this many seconds of the moment shown.
    public static let skyEveryS = 5.0
    /// The time slider's ends: the Sun this far below the horizon, morning and evening.
    public static let rangeDepressionDeg = 19.8
    /// The widest picture rendered (px).
    public static let maxRenderWidth = 720
    /// The picture is redrawn at most this many times while partly from AWS heights, this far apart (s); a preview is
    /// drawn when the real one takes longer than previewAfterS.
    public static let maxRedraws = 3
    public static let retryS = 60.0
    public static let previewAfterS = 1.5

    /// Which of the server's horizons a direction belongs to: the east's (sunrise) or the west's (sunset).
    public static func facing(_ azDeg: Double) -> SolarEvent { norm(azDeg) >= 180 ? .sunset : .sunrise }

    /// An angle brought into 0..360.
    public static func norm(_ a: Double) -> Double { (a.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) }

    /// An angle's difference brought into -180..180.
    public static func wrapDeg(_ d: Double) -> Double { (d.truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180 }

    /// The vantage point of the horizon set that serves this event in this direction: the point whose visible sunrise the
    /// calendar lists (`winner`) wherever its horizon gives the calendar a threshold, elsewhere the website's spotFor. The
    /// spotFor pick (the point seeing lowest in standard air) need not be the one whose visible time wins in the day's air.
    public static func vantage(_ set: HorizonSet?, _ event: SolarEvent, azDeg: Double, winner: HorizonSetPoint? = nil) -> HorizonSetPoint? {
        guard let set = set else { return nil }
        if let w = winner, event == .sunrise, covers(w, event, azDeg: azDeg) { return w }
        return SunriseVantage.spot(set, event, azDeg: norm(azDeg))
    }

    /// Whether a vantage point's horizon gives the visible times a threshold toward a direction.
    static func covers(_ point: HorizonSetPoint, _ event: SolarEvent, azDeg: Double) -> Bool {
        let az = (point.horizon(event) ?? []).filter { $0.isDem && $0.distanceKm != nil }.map { norm($0.azimuthDeg) }.sorted()
        return ServerHorizon.bracket(az, azDeg, maxGapDeg: setGapDeg) != nil
    }

    /// The calendar's air (getRefractionFor) and, with `thresholds`, its thresholds for a vantage point's horizon toward an
    /// event, from the eye `eyeExtraM` above it (the place itself, its eye on the ground, without a vantage point). Ray
    /// traces: call it off the main thread. The calculator is made for it alone (as the context makes its own), so drawing
    /// with it on the main thread never waits for the place's other calculations.
    public static func check(context: ROYZmanimContext, place: GeoLocation, date: LocalDate, event: SolarEvent,
                             vantage: HorizonSetPoint?, eyeExtraM: Double, thresholds: Bool) -> HorizonCheck {
        let calc = ROYSPACalculator.forZemanim(geoLocation: place, atmosphereProvider: context.atmosphereProvider,
                                               humidity: context.settings.humidity, seaSurfaceLayer: context.settings.seaSurfaceLayer)
        let eyeM = vantage.map { $0.height + eyeExtraM }
        let geo = GeoLocation(locationName: "", latitude: vantage?.lat ?? place.getLatitude(), longitude: vantage?.lon ?? place.getLongitude(),
                              elevation: max(0, eyeM ?? 0), timeZone: place.getTimeZone())
        let observer = ObserverHeight(heightM: eyeM, groundM: vantage?.ground)
        let air = calc.getRefractionFor(date, geo, event, observer)
        var th: HorizonThresholds?
        if thresholds, let profile = vantage?.horizon(event), profile.count >= 2 {
            th = calc.getHorizonThresholds(date, geo, profile, event, observer)
        }
        return HorizonCheck(air: air, calc: calc, geo: geo, thresholds: th)
    }

    /// The vantage point serving the side of the sky the Sun is on at a moment (its direction from the place), for the
    /// day's anchor.
    public static func anchorVantage(context: ROYZmanimContext, place: GeoLocation, event: SolarEvent, at instant: Date,
                                     winner: HorizonSetPoint?) -> HorizonSetPoint? {
        let calc = ROYSPACalculator.forZemanim(geoLocation: place, atmosphereProvider: nil)
        let geo = GeoLocation(locationName: "", latitude: place.getLatitude(), longitude: place.getLongitude(), elevation: 0,
                              timeZone: place.getTimeZone())
        let az = calc.sunTrue(julianDay(instant), geo).1
        guard let v = vantage(context.horizon, event, azDeg: az, winner: winner), v.horizon(event) != nil else { return nil }
        return v
    }

    /// A date's visible sunrise of a kind traced afresh now, by the calendar's own calculator and options (the calendar may
    /// show one stored by an earlier run: if the two differ, the stored one is stale), and the vantage point it is seen from
    /// (the earliest of the set's points, as getVisibleSunrise takes it). nil without a horizon or a sunrise. A ray trace:
    /// call it off the main thread.
    public static func freshSunrise(context: ROYZmanimContext, geoLocation: GeoLocation, date: LocalDate, kind: SunriseKind) -> HorizonWinner? {
        guard let set = context.horizon, !set.points.isEmpty else { return nil }
        let options = kind == .fullReveal
            ? VisibleOptions(limbPoints: 24, stepSeconds: 10, inversionCorrection: false, limb: "full")
            : ROYZmanimCalendar.firstGlimpse
        guard let first = context.tracer(for: geoLocation).getVisibleEvents(date, geoLocation, set, .sunrise, options).first,
              first.epochMs.isFinite else { return nil }
        let point = set.points.first { $0.lat == first.lat && $0.lon == first.lon && $0.height == first.height }
        return HorizonWinner(time: Date(timeIntervalSince1970: first.epochMs.rounded() / 1000), point: point)
    }

    static func julianDay(_ instant: Date) -> Double { instant.timeIntervalSince1970 / 86400 + JD_UNIX_EPOCH }

    // MARK: The Sun against the ridge

    /// How far the picture's ridge stands from the calendar's toward the Sun at the calendar's sunrise / sunset (the Netz
    /// screen's offset): the Sun is moved by it, so at that moment its limb is on the drawn line. One amount for the day,
    /// not one per azimuth, so the Sun moves steadily over the bumps of the drawn terrain. nil where either ridge is missing.
    public static func anchor(at instant: Date?, check: HorizonCheck?, horizon: ServerHorizon, pano: Panorama?) -> SunAnchor? {
        guard let instant = instant, let check = check, let pano = pano else { return nil }
        let st = check.sunTrue(instant)
        let p = placeSun(st, check: check, horizon: horizon, pano: pano, anchor: nil)
        guard let ridge = p.ridge, let drawn = p.drawnRidge else { return nil }
        return SunAnchor(bend: max(-maxSunBendDeg, min(maxSunBendDeg, ridge - drawn)), ridge: ridge)
    }

    /// The Sun at a moment (`sun`: its true altitude and azimuth from the place) as the calendar sees it against its horizon,
    /// with the calendar's own test against its thresholds; without the calendar's air yet, standard air and the drawn ridge.
    public static func placeSun(_ sun: (alt: Double, az: Double), at instant: Date, check: HorizonCheck?, horizon: ServerHorizon,
                                pano: Panorama?, anchor: SunAnchor?) -> SunPlacement {
        guard let check = check else { return placeSun(sun, check: nil, horizon: horizon, pano: pano, anchor: anchor) }
        let st = check.sunTrue(instant)
        var placed = placeSun(st, check: check, horizon: horizon, pano: pano, anchor: anchor)
        guard let threshold = check.thresholdAt(st.az) else { return placed }
        placed.calTrue = st.alt
        placed.calRadius = check.air.sunRadiusDeg
        placed.calThreshold = threshold
        return placed
    }

    /// The anchor's share at a Sun this high (apparent centre) over the day's ridge: all of it near the ridge, none well above.
    static func anchorShare(_ centre: Double, _ anchor: SunAnchor) -> Double {
        max(0, min(1, (sunBendFadeToDeg - (centre - anchor.ridge)) / (sunBendFadeToDeg - sunBendFullToDeg)))
    }

    static func placeSun(_ sun: (alt: Double, az: Double), check: HorizonCheck?, horizon: ServerHorizon, pano: Panorama?,
                         anchor: SunAnchor?) -> SunPlacement {
        let server = horizon.at(sun.az)
        let t = sun.alt
        guard let check = check else {
            // until the calendar's air is ready: standard refraction, the drawn ridge
            let c = SkyColors.apparentAltitude(t), r = SkyColors.sunRadiusDeg
            return SunPlacement(trueAlt: t, azimuth: sun.az, top: c + r, bottom: c - r, ridge: pano?.skylineAlt(azDeg: sun.az),
                                ridgeKm: nil, calendarAir: false, weather: false, drawnCentre: c, drawnHalfHeight: r)
        }
        let air = check.air
        let sd = air.sunRadiusDeg
        let top = air.apparentOf(t + sd), bottom = air.apparentOf(t - sd)
        let centre = (top + bottom) / 2
        // drawn where the calendar puts it, moved by the day's anchor while it is near the ridge
        let drawnCentre = centre - (anchor.map { $0.bend * anchorShare(centre, $0) } ?? 0)
        guard let server = server, let pano = pano, let serverKm = server.distanceKm, let serverM = server.heightM else {
            return SunPlacement(trueAlt: t, azimuth: sun.az, top: top, bottom: bottom, ridge: pano?.skylineAlt(azDeg: sun.az),
                                ridgeKm: nil, calendarAir: false, weather: air.provided, drawnCentre: drawnCentre,
                                drawnHalfHeight: (top - bottom) / 2)
        }
        // the ridge exactly as the calendar reduces it (its own floor, the highest of the point and its alternates, never
        // below the sea horizon); which of them it is, for the distance and for where the drawing puts it
        let ridge = horizon.around(sun.az).map { r in check.ridgeOf(r.0) + (check.ridgeOf(r.1) - check.ridgeOf(r.0)) * r.2 }
            ?? check.ridgeOf(server)
        var km = serverKm, hm = serverM
        var best = check.elevationOf(serverM, serverKm * 1000)
        for a in server.alternates ?? [] where a.count >= 2 {
            let e = check.elevationOf(a[1], a[0] * 1000)
            if e > best { best = e; km = a[0]; hm = a[1] }
        }
        // where the picture has the ridge toward the Sun: its drawn top; where nothing was drawn there, the server's point
        // drawn as the panorama would draw it (straight lines from the eye, the Earth's curvature less k)
        let drawn = pano.skylineAlt(azDeg: sun.az)
            ?? SunriseVantage.elevationAngle(observerM: pano.eyeM, heightM: hm, distM: km * 1000)
        return SunPlacement(trueAlt: t, azimuth: sun.az, top: top, bottom: bottom, ridge: ridge, ridgeKm: km, calendarAir: true,
                            weather: air.provided, drawnCentre: drawnCentre, drawnHalfHeight: (top - bottom) / 2, drawnRidge: drawn)
    }

    // MARK: A marked direction

    /// What a marked direction's ridge is: the drawn ridge's altitude and, where the server has the horizon there, its ridge as
    /// the calendar traces it (when the vantage point is `checkVantage`, the one `check` was made for) and how far and high it is.
    public static func marker(azDeg az: Double, set: HorizonSet?, pano: Panorama?, checkVantage: HorizonSetPoint?,
                              check: HorizonCheck?, winner: HorizonSetPoint?) -> HorizonMarker {
        let facing = facing(az)
        let v = vantage(set, facing, azDeg: az, winner: winner)
        let p = ServerHorizon(v?.horizon(facing)).at(az)
        var m = HorizonMarker(azimuthDeg: az, drawnDeg: pano?.skylineAlt(azDeg: az))
        if let p = p {
            if let check = check, let cv = checkVantage, v == cv { m.calendarDeg = check.ridgeOf(p) }
            m.distanceKm = p.distanceKm
            m.heightM = p.heightM
        }
        return m
    }
}

/// The server's horizon toward a direction: its DEM points by azimuth.
public struct ServerHorizon: Sendable {
    let pts: [HorizonPoint]
    let az: [Double]

    public init(_ profile: [HorizonPoint]?) {
        pts = (profile ?? []).filter { $0.isDem && $0.distanceKm != nil }.sorted { HorizonScene.norm($0.azimuthDeg) < HorizonScene.norm($1.azimuthDeg) }
        az = pts.map { HorizonScene.norm($0.azimuthDeg) }
    }

    public var isEmpty: Bool { pts.isEmpty }

    /// The nearest point within maxGapDeg of a direction, else nil (no server horizon there).
    public func at(_ azDeg: Double) -> HorizonPoint? {
        guard !pts.isEmpty else { return nil }
        let a = HorizonScene.norm(azDeg)
        var lo = 0, hi = az.count
        while lo < hi { let m = (lo + hi) / 2; if az[m] < a { lo = m + 1 } else { hi = m } }
        let i = lo
        var best: HorizonPoint?, bestD = HorizonScene.maxGapDeg
        for j in [i - 1, i, i + 1, 0, pts.count - 1] where j >= 0 && j < pts.count {
            let d = abs(HorizonScene.wrapDeg(az[j] - a))
            if d <= bestD { bestD = d; best = pts[j] }
        }
        return best
    }

    /// The two points either side of a direction and how far along from the first it is (as the visible times interpolate).
    public func around(_ azDeg: Double) -> (HorizonPoint, HorizonPoint, Double)? {
        guard pts.count >= 2, let b = Self.bracket(az, azDeg) else { return nil }
        return (pts[b.0], pts[b.1], b.2)
    }

    /// The indices either side of a direction in sorted azimuths and the fraction along; nil over a gap wider than the
    /// visible times interpolate across.
    static func bracket(_ az: [Double], _ a0: Double, maxGapDeg: Double = HorizonScene.maxInterpolationGapDeg) -> (Int, Int, Double)? {
        let n = az.count
        guard n >= 2 else { return nil }
        let a = HorizonScene.norm(a0)
        var lo: Int, hi: Int
        if a < az[0] || a >= az[n - 1] { lo = n - 1; hi = 0 } else {
            lo = 0; hi = n - 1
            while hi - lo > 1 { let m = (lo + hi) >> 1; if az[m] <= a { lo = m } else { hi = m } }
        }
        let gap = HorizonScene.norm(az[hi] - az[lo])
        if gap > maxGapDeg { return nil }
        return (lo, hi, gap == 0 ? 0 : HorizonScene.norm(a - az[lo]) / gap)
    }
}

/// The calendar's air and its own thresholds for the vantage point shown (what its visible times compare the Sun with).
/// Its elevations are kept per point (each a ray trace).
public final class HorizonCheck: @unchecked Sendable {
    public let air: RefractionView
    let calc: ROYSPACalculator
    public let geo: GeoLocation
    public let thresholds: HorizonThresholds?
    private let lock = NSLock()
    private var ridges: [HorizonPoint: Double] = [:]
    private var elevations: [String: Double] = [:]

    init(air: RefractionView, calc: ROYSPACalculator, geo: GeoLocation, thresholds: HorizonThresholds?) {
        self.air = air; self.calc = calc; self.geo = geo; self.thresholds = thresholds
    }

    /// The calendar's own Sun position for the vantage point: true altitude and azimuth.
    public func sunTrue(_ instant: Date) -> (alt: Double, az: Double) {
        let s = calc.sunTrue(HorizonScene.julianDay(instant), geo)
        return (s.0, s.1)
    }

    /// The air's ridgeOf, kept per point.
    public func ridgeOf(_ p: HorizonPoint) -> Double {
        lock.lock()
        if let v = ridges[p] { lock.unlock(); return v }
        lock.unlock()
        let v = air.ridgeOf(p)
        lock.lock(); ridges[p] = v; lock.unlock()
        return v
    }

    /// The air's elevationOf, kept per height and distance.
    public func elevationOf(_ heightM: Double, _ distM: Double) -> Double {
        let key = "\(heightM)|\(distM)"
        lock.lock()
        if let v = elevations[key] { lock.unlock(); return v }
        lock.unlock()
        let v = air.elevationOf(heightM, distM)
        lock.lock(); elevations[key] = v; lock.unlock()
        return v
    }

    /// The threshold toward a direction, interpolated as the visible times over a horizon set do (across at most setGapDeg);
    /// nil where they would find no horizon.
    public func thresholdAt(_ a0: Double) -> Double? {
        guard let th = thresholds, th.azimuthDeg.count >= 2 else { return nil }
        let az = th.azimuthDeg, thr = th.thresholdDeg
        let n = az.count
        let a = HorizonScene.norm(a0)
        var lo: Int, hi: Int
        if a < az[0] || a >= az[n - 1] { lo = n - 1; hi = 0 } else {
            lo = 0; hi = n - 1
            while hi - lo > 1 { let m = (lo + hi) >> 1; if az[m] <= a { lo = m } else { hi = m } }
        }
        let gap = HorizonScene.norm(az[hi] - az[lo])
        if gap == 0 { return max(thr[lo], thr[hi]) }
        if gap > HorizonScene.setGapDeg { return nil }
        return thr[lo] + (thr[hi] - thr[lo]) * HorizonScene.norm(a - az[lo]) / gap
    }
}

/// How far the picture's ridge stands from the calendar's toward the Sun at the calendar's sunrise / sunset (deg), and the
/// calendar's ridge then.
public struct SunAnchor: Hashable, Sendable {
    public var bend: Double
    public var ridge: Double
}

/// The Sun at a moment as the calendar sees it against its horizon, and where to draw it on the panorama (whose terrain is
/// in standard air). top / bottom: the apparent altitudes of its limbs; ridge: the ridge's apparent elevation toward it, both
/// in the calendar's air when the server has the ridge there (else the drawn ridge and standard air); drawnCentre /
/// drawnHalfHeight: the disc on the panorama, moved by the day's anchor.
public struct SunPlacement: Hashable, Sendable {
    public var trueAlt: Double, azimuth: Double, top: Double, bottom: Double
    public var ridge: Double?, ridgeKm: Double?
    public var calendarAir: Bool, weather: Bool
    public var drawnCentre: Double, drawnHalfHeight: Double
    /// The picture's own ridge toward the Sun (apparent, standard air), where the server has one there too.
    public var drawnRidge: Double?
    /// The calendar's own test: the Sun's true altitude by its own position, its radius, and its threshold toward it (true deg).
    public var calTrue: Double?, calRadius: Double?, calThreshold: Double?

    init(trueAlt: Double, azimuth: Double, top: Double, bottom: Double, ridge: Double?, ridgeKm: Double?, calendarAir: Bool,
         weather: Bool, drawnCentre: Double, drawnHalfHeight: Double, drawnRidge: Double? = nil) {
        self.trueAlt = trueAlt; self.azimuth = azimuth; self.top = top; self.bottom = bottom; self.ridge = ridge
        self.ridgeKm = ridgeKm; self.calendarAir = calendarAir; self.weather = weather; self.drawnCentre = drawnCentre
        self.drawnHalfHeight = drawnHalfHeight; self.drawnRidge = drawnRidge
    }

    public var centre: Double { (top + bottom) / 2 }
}

/// The calendar's visible sunrise of a date and the vantage point it is seen from.
public struct HorizonWinner: Sendable {
    public let time: Date
    public let point: HorizonSetPoint?
}

/// A marked direction's ridge: drawn, as the calendar traces it, and the server point's distance and height.
public struct HorizonMarker: Hashable, Sendable {
    public var azimuthDeg: Double
    public var drawnDeg: Double?
    public var calendarDeg: Double?
    public var distanceKm: Double?
    public var heightM: Double?
}
