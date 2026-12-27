import XCTest
@testable import ROYZmanimKit

/// The Android app's ZmanRemindersTest, and how iOS works out which reminders were given.
final class ZmanRemindersTests: XCTestCase {
    private let minute = 60.0, day = 86_400.0
    private let mga = Date(timeIntervalSince1970: 1_797_230_024)
    private let key = "Sof Zman Shma MGA", title = "סוף זמן שמע מג\"א"

    /// Reminders with this zman's set, 20 minutes before it unless said otherwise.
    private func reminders(minutesBefore: Double = 20) -> ZmanReminders {
        var reminders = ZmanReminders()
        reminders.add(.init(id: "mga", key: key, title: title, zman: mga, notifyAt: mga.addingTimeInterval(-minutesBefore * minute)))
        return reminders
    }

    private func action(_ reminders: inout ZmanReminders, zman: Date, minutesBefore: Double = 20, now: Date) -> ZmanReminders.Action {
        reminders.action(key: key, title: title, zman: zman, notifyAt: zman.addingTimeInterval(-minutesBefore * minute), now: now)
    }

    func testAZmanThatMovedLaterIsNotGivenAgain() {
        var r = reminders()
        let now = mga.addingTimeInterval(-20 * minute + 10), moved = mga.addingTimeInterval(37)
        r.beginSetting(pending: [], delivered: [], now: now) // given and dismissed
        XCTAssertEqual(action(&r, zman: moved, now: now), .correct(id: "mga"))
        // and it stays the same one the next times, also as it goes on moving
        r.beginSetting(pending: [], delivered: ["mga"], now: now)
        XCTAssertEqual(action(&r, zman: mga.addingTimeInterval(29 * minute), now: now), .correct(id: "mga"))
        XCTAssertEqual(action(&r, zman: mga.addingTimeInterval(50 * minute), now: now), .correct(id: "mga"))
        XCTAssertEqual(action(&r, zman: moved.addingTimeInterval(50 * minute), now: mga.addingTimeInterval(40 * minute)), .skip) // its time passed
    }

    func testOtherZmanimAreNotTheSame() {
        var r = reminders()
        let now = mga.addingTimeInterval(-10 * minute)
        r.beginSetting(pending: [], delivered: [], now: now)
        let soon = mga.addingTimeInterval(minute)
        XCTAssertEqual(r.action(key: key, title: "Fast Starts", zman: soon, notifyAt: soon, now: now), .schedule) // shares the key
        XCTAssertEqual(action(&r, zman: mga.addingTimeInterval(day), now: now), .schedule) // the next day
        XCTAssertEqual(action(&r, zman: mga.addingTimeInterval(180 * minute), now: now), .schedule) // after a flight
    }

    func testAReminderSkippedOverIsGivenOnce() {
        let now = mga.addingTimeInterval(-20 * minute - 21), moved = mga.addingTimeInterval(-37) // between the new time and the old one
        var r = reminders()
        r.beginSetting(pending: ["mga"], delivered: [], now: now)
        XCTAssertEqual(action(&r, zman: moved, now: now), .giveNow)
        r.add(.init(id: "again", key: key, title: title, zman: moved, notifyAt: now))
        r.beginSetting(pending: [], delivered: [], now: now.addingTimeInterval(5))
        XCTAssertEqual(action(&r, zman: moved, now: now.addingTimeInterval(5)), .skip)
    }

    func testAReminderRemovedJustBeforeItsTimeIsStillGiven() {
        var r = reminders()
        let now = mga.addingTimeInterval(-20 * minute + 2)
        r.beginSetting(pending: ["mga"], delivered: [], now: now) // removed while waiting, and its time passed meanwhile
        XCTAssertEqual(action(&r, zman: mga, now: now), .giveNow)
        r = reminders()
        r.beginSetting(pending: ["mga"], delivered: ["mga"], now: now) // given at the last moment
        XCTAssertEqual(action(&r, zman: mga, now: now), .skip)
    }

    func testWhatWasNotSetIsNotMissed() {
        var r = ZmanReminders()
        let now = mga.addingTimeInterval(-10 * minute)
        r.beginSetting(pending: [], delivered: [], now: now)
        XCTAssertEqual(action(&r, zman: mga, now: now), .skip) // e.g. just installed
        XCTAssertEqual(action(&r, zman: mga.addingTimeInterval(day), now: now), .schedule)
    }

    func testAReminderAtTheZmanItselfIsGivenOnlyALittleLate() {
        var r = reminders(minutesBefore: 0)
        let moved = mga.addingTimeInterval(-37)
        r.beginSetting(pending: ["mga"], delivered: [], now: mga.addingTimeInterval(-21))
        XCTAssertEqual(action(&r, zman: moved, minutesBefore: 0, now: mga.addingTimeInterval(-21)), .giveNow)
        XCTAssertEqual(action(&r, zman: moved, minutesBefore: 0, now: mga.addingTimeInterval(10 * minute)), .skip) // long over
    }

    func testOldZmanimAreForgotten() {
        var r = ZmanReminders()
        for i in 0..<10 {
            let zman = mga.addingTimeInterval(Double(i) * day)
            r.add(.init(id: "\(i)", key: key, title: title, zman: zman, notifyAt: zman))
            r.beginSetting(pending: [], delivered: [], now: zman.addingTimeInterval(1))
        }
        XCTAssertEqual(r.given.map(\.id), ["8", "9"])
    }

    func testItIsSavedWhole() throws {
        var r = reminders()
        r.beginSetting(pending: [], delivered: [], now: mga)
        r.add(.init(id: "next", key: key, title: title, zman: mga.addingTimeInterval(day), notifyAt: mga.addingTimeInterval(day)))
        XCTAssertEqual(try JSONDecoder().decode(ZmanReminders.self, from: JSONEncoder().encode(r)), r)
    }
}
