import XCTest
import KosherSwift
@testable import ROYZmanimKit

/// The path media are held weakly, with only the last few kept (Android 2b9b187): a month of visible sunrises leaves no more
/// than PathMediumCache.recentLimit alive, and going back over the days (the cached thresholds' media dropped and built
/// again) gives the same times.
final class PathMediumMemoryTests: XCTestCase {
    func testAMonthKeepsOnlyTheRecentMediaAndRebuildsTheSame() async throws {
        let place = try XCTUnwrap(try RefractionFixtures.places().first { $0.slug.hasPrefix("lakewood") })
        let run = try GoldenDataTests().makeRun(place)
        let data = await run.loader.load(place.lat, place.lon)
        let set = try XCTUnwrap(data.horizon)
        XCTAssertNotNil(data.provider)
        let geo = GeoLocation(locationName: "p", latitude: place.lat, longitude: place.lon, elevation: max(0, set.points[0].height),
                              timeZone: TimeZone(identifier: "America/New_York")!)
        let calc = ROYSPACalculator.forZemanim(geoLocation: geo, atmosphereProvider: data.provider)
        let from = run.loader.yesterday(at: place.lon)
        func times() -> [Double] {
            (0..<33).flatMap { i -> [Double] in
                let d = from.adding(days: i).localDate
                return [calc.getVisibleSunrise(d, geo, set), calc.getVisibleSunset(d, geo, set)]
            }
        }
        let first = times()
        XCTAssertLessThanOrEqual(PathMediumCache.shared.liveCount, PathMediumCache.recentLimit)
        let second = times()
        XCTAssertEqual(first.map { $0.bitPattern }, second.map { $0.bitPattern })
        XCTAssertTrue(first.contains { $0.isFinite })
        XCTAssertLessThanOrEqual(PathMediumCache.shared.liveCount, PathMediumCache.recentLimit)
    }
}
