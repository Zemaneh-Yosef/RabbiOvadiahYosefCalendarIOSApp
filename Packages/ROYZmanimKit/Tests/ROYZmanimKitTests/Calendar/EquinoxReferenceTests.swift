import KosherSwift
import XCTest
@testable import ROYZmanimKit

/// The degree-based dawn and nightfall count from 17 March in the place's monthly average air, and haze never moves tzet past solar
/// midnight (the website's _tests/core/equinox-reference.test.mjs; CALCULATION-INVARIANTS.md).
final class EquinoxReferenceTests: XCTestCase {
    private let newYork = GeoLocation(locationName: "test", latitude: 40.71, longitude: -74, elevation: 0, timeZone: TimeZone(identifier: "America/New_York")!)
    private let june = LocalDate(year: 2027, month: 6, day: 1)
    private let settings = ROYZmanimSettings(elevationChoice: .userOff, inIsrael: false)

    private func normals(_ c: Double) -> AtmosphereProvider {
        MonthlyClimateProvider(ClimateNormals(minC: Array(repeating: c, count: 12), meanC: Array(repeating: c + 5, count: 12)))!
    }

    /// A forecast for every day, at 15 degrees but on 17 March.
    private func forecast(march: Double) -> AtmosphereProvider {
        ClosureAtmosphereProvider { date, _, _ in .surface(temperatureC: date.month == 3 && date.day == 17 ? march : 15) }
    }

    private func calendar(march: Double, normals monthly: AtmosphereProvider?, on date: LocalDate) -> ROYZmanimCalendar {
        let context = ROYZmanimContext(settings: settings, atmosphereProvider: ChainedAtmosphereProvider(forecast(march: march), monthly), monthlyProvider: monthly)
        return ROYZmanimCalendar(geoLocation: newYork, context: context, localDate: date)
    }

    private func times(_ c: ROYZmanimCalendar) throws -> [Date] { [try XCTUnwrap(c.getAlosAmudeiHoraah()), try XCTUnwrap(c.getTzaisAmudeiHoraah())] }

    func testMarchWeatherDoesNotMoveTheYearButItsAverageDoes() throws {
        let mild = try times(calendar(march: 15, normals: normals(8), on: june))
        XCTAssertEqual(try times(calendar(march: -5, normals: normals(8), on: june)), mild)
        XCTAssertNotEqual(try times(calendar(march: 15, normals: normals(-8), on: june)), mild)
        // no averages at hand: standard air, not that day's weather
        XCTAssertEqual(try times(calendar(march: -5, normals: nil, on: june)), try times(calendar(march: 15, normals: nil, on: june)))
    }

    func testTheDaysOwnSunsetKeepsItsWeather() throws {
        let march = LocalDate(year: 2027, month: 3, day: 17)
        let cold = calendar(march: -5, normals: normals(8), on: march)
        _ = try times(cold)
        XCTAssertNotEqual(try XCTUnwrap(cold.getSeaLevelSunset()), try XCTUnwrap(calendar(march: 15, normals: normals(8), on: march).getSeaLevelSunset()))
        XCTAssertEqual(cold.localDate, march)
    }

    func testADateHasTheSameTimesHoweverTheCalendarGotToIt() throws {
        let reused = calendar(march: -5, normals: normals(8), on: LocalDate(year: 2026, month: 12, day: 25))
        for date in [LocalDate(year: 2027, month: 1, day: 1), june, LocalDate(year: 2028, month: 2, day: 29), LocalDate(year: 2026, month: 7, day: 1)] {
            reused.localDate = date
            XCTAssertEqual(try times(reused), try times(calendar(march: -5, normals: normals(8), on: date)), "\(date)")
        }
    }

    /// The watch, on 17 March itself: that day's own times, and the reference in average air.
    func testTheWatchCountsAsThePhone() throws {
        let march = LocalDate(year: 2027, month: 3, day: 17)
        for date in [march, LocalDate(year: 2027, month: 3, day: 10)] {
            let phone = calendar(march: -5, normals: normals(8), on: date)
            let day = phone.syncedDay(), reference = phone.syncedEquinox()
            phone.localDate = march
            let own = phone.syncedDay()
            phone.localDate = date
            let watch = ROYZmanimCalendar(geoLocation: newYork, context: .standard(settings), localDate: date)
            watch.syncedDays = { $0 == date ? day : $0 == march ? own : nil }
            XCTAssertNotEqual(try times(watch), try times(phone), "a table from before this has the day itself")
            watch.syncedEquinoxes = { $0 == march ? reference : nil }
            for (a, b) in zip(try times(watch), try times(phone)) { XCTAssertEqual(a.timeIntervalSince(b), 0, accuracy: 0.002, "\(date)") }
            XCTAssertEqual(watch.getSeaLevelSunset(), phone.getSeaLevelSunset())
        }
    }

    /// A calendar whose haze delay is given.
    private final class Hazy: ROYZmanimCalendar {
        var delay: TimeInterval = 0
        override func getHazeDelay(degree: Double) -> TimeInterval? { delay }
    }

    func testHazeNeverMovesTzetPastSolarMidnight() throws {
        let north = GeoLocation(locationName: "test", latitude: 59.4, longitude: 25.7, elevation: 0, timeZone: TimeZone(identifier: "Europe/Helsinki")!)
        let calendar = Hazy(geoLocation: north, context: .standard(settings), localDate: june)
        let plain = try XCTUnwrap(calendar.getDegreeTzetWithHaze(degree: 7.165)), midnight = try XCTUnwrap(calendar.getSolarMidnight())
        let room = midnight.timeIntervalSince(plain)
        XCTAssertGreaterThan(room, 60)
        calendar.delay = room + 300
        XCTAssertEqual(calendar.getDegreeTzetWithHaze(degree: 7.165), midnight)
        calendar.delay = 60
        XCTAssertEqual(try XCTUnwrap(calendar.getDegreeTzetWithHaze(degree: 7.165)).timeIntervalSince(plain), 60, accuracy: 1e-6, "a delay with room is unchanged")
        calendar.delay = -60
        XCTAssertEqual(try XCTUnwrap(calendar.getDegreeTzetWithHaze(degree: 7.165)).timeIntervalSince(plain), -60, accuracy: 1e-6)
    }
}
