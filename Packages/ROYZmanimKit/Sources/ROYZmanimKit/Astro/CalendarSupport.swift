// CalendarSupport.swift — the small pieces of core/ROYZmanim.js the calendar integration needs around the calculator:
// calculatorFor (how the website builds its calculator from a ZemanimConfig) and the GeoLocation baseLevelDay hands
// KosherJava for an elevated time over a base level. The calendar class itself is not ported here.

import Foundation
import KosherSwift

public extension ROYSPACalculator {
    /// ROYZmanim.js calculatorFor: the calculator a calendar uses for a config and place. The provider changes every
    /// sunrise / sunset the calendar computes (sea-level and elevated too), not only the visible sunrise. Humidity and
    /// the sea surface layer are off unless asked for, as on the website.
    static func forZemanim(geoLocation: GeoLocation, atmosphereProvider: AtmosphereProvider?, humidity: Bool = false,
                           seaSurfaceLayer: Bool = false) -> ROYSPACalculator {
        let calc = ROYSPACalculator()
        calc.setAtmosphereProvider(atmosphereProvider)
        calc.setHumidity(humidity)
        calc.setSeaSurfaceLayer(seaSurfaceLayer)
        calc.configureForLocation(geoLocation)
        return calc
    }

    /// The base level of the day's sunrise or sunset for the person's place (ROYZmanim.baseLevelDay's levelOf): the Sun's
    /// azimuth at the sea-level time (seaLevelEpochMs) picks the horizon set's entry. nil = count as before.
    func baseLevel(on date: LocalDate, geoLocation: GeoLocation, horizon: HorizonSet, event: SolarEvent, seaLevelEpochMs: Double, own: OwnBase? = nil,
                   standIn: OwnBase? = nil) -> SetBaseLevel? {
        guard seaLevelEpochMs.isFinite else { return nil }
        let az = solarAzimuth(epochMs: seaLevelEpochMs.rounded(), geoLocation: geoLocation)
        return getBaseLevelFromSet(date, geoLocation, horizon, event, azimuthDeg: az, own: own, standIn: standIn)
    }
}

public enum BaseLevelGeometry {
    /// The GeoLocation ROYZmanim.baseLevelDay builds for an elevated time with the eye and the base given: KosherJava takes
    /// no negative heights but uses only the difference, so an eye or base below sea level raises both by the same amount.
    /// Use it with adjustForElevation (the calendar's useElevation) on.
    public static func geoLocation(like geo: GeoLocation, eyeM: Double, baseM: Double) -> GeoLocation {
        let lift = max(0, -min(eyeM, baseM))
        let g = GeoLocation(locationName: geo.getLocationName(), latitude: geo.getLatitude(), longitude: geo.getLongitude(),
                            elevation: eyeM + lift, timeZone: geo.getTimeZone())
        g.setHorizonElevationAtSunrise(horizonElevationAtSunrise: min(baseM, eyeM) + lift)
        g.setHorizonElevationAtSunset(horizonElevationAtSunset: min(baseM, eyeM) + lift)
        return g
    }
}
