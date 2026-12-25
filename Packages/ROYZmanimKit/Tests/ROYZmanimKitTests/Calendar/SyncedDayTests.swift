import KosherSwift
import XCTest
@testable import ROYZmanimKit

/// The watch and the widgets: every zman from the days another calendar prepared.
final class SyncedDayTests: XCTestCase {
    private let geo = GeoLocation(locationName: "Jerusalem", latitude: 31.778, longitude: 35.235, elevation: 0, timeZone: TimeZone(identifier: "Asia/Jerusalem")!)
    private let date = LocalDate(year: 2026, month: 12, day: 24)

    private func calendar() -> ROYZmanimCalendar {
        ROYZmanimCalendar(geoLocation: geo, context: .standard(ROYZmanimSettings(elevationChoice: .userOff, inIsrael: true)), localDate: date)
    }

    func testAmudeiHoraahZmanimUseThePreparedEquinox() throws {
        let equinox = ROYZmanimCalendar.equinox(of: date)
        XCTAssertEqual(equinox.description, "2026-03-17")
        let own = calendar()
        let today = own.syncedDay()
        own.localDate = equinox
        var spring = own.syncedDay()
        own.localDate = date

        let synced = calendar()
        synced.syncedDays = { [self.date.description: today, equinox.description: spring][$0.description] }
        XCTAssertEqual(try XCTUnwrap(synced.getAlosAmudeiHoraah()), try XCTUnwrap(own.getAlosAmudeiHoraah()))
        XCTAssertEqual(try XCTUnwrap(synced.getTzaisAmudeiHoraah()), try XCTUnwrap(own.getTzaisAmudeiHoraah()))

        // that day's sunset a minute later in the prepared times: nightfall is measured from it
        spring.seaLevelSunset = spring.seaLevelSunset?.addingTimeInterval(60)
        synced.syncedDays = { [self.date.description: today, equinox.description: spring][$0.description] }
        XCTAssertLessThan(try XCTUnwrap(synced.getTzaisAmudeiHoraah()), try XCTUnwrap(own.getTzaisAmudeiHoraah()).addingTimeInterval(-30))
        XCTAssertEqual(synced.localDate, date)
    }
}
