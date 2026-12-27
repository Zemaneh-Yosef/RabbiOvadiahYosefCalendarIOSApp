// ZmanReminders.swift — which zman reminders were set and which were given (the Android app's notifications/ZmanReminders.java,
// commit adaccd0).

import Foundation

/// A zman's time changes when the user moves or new weather or elevation data arrive, and the reminders are set again. The same zman
/// is recognized by its key and title, at a time close to the saved one, so that it isn't given twice, or skipped because it moved to
/// before now. Android notes a reminder when it is given; iOS doesn't run the app then, so it is worked out when they are set again.
public struct ZmanReminders: Codable, Equatable {
    public struct Reminder: Codable, Equatable {
        /// The notification's identifier.
        public let id: String
        /// The zman's name in the settings, and as it is shown: some share the first.
        public let key: String, title: String
        public var zman: Date
        public let notifyAt: Date

        public init(id: String, key: String, title: String, zman: Date, notifyAt: Date) {
            self.id = id
            self.key = key
            self.title = title
            self.zman = zman
            self.notifyAt = notifyAt
        }

        func isSame(key: String, title: String, zman: Date) -> Bool {
            self.key == key && self.title == title && abs(self.zman.timeIntervalSince(zman)) <= ZmanReminders.sameZman
        }
    }

    public enum Action: Equatable {
        case schedule
        /// Its time passed without it being given, because the zman moved earlier: give it now.
        case giveNow
        /// It was given, before the zman moved: only correct that notification, if it is still there.
        case correct(id: String)
        case skip
    }

    /// Covers driving and new data. After a flight, a zman hours later is notified again.
    static let sameZman: TimeInterval = 30 * 60
    /// A reminder set for the time of the zman itself is still given if the zman moved to a few minutes ago.
    static let late: TimeInterval = 5 * 60
    static let keep: TimeInterval = 2 * 86_400

    private(set) var given: [Reminder] = []
    /// The ones set the last time that were not given.
    private(set) var missing: [Reminder] = []
    private(set) var scheduled: [Reminder] = []

    public init() {}

    /// Before the reminders are set again.
    /// - Parameters:
    ///   - pending: the notifications that were still waiting when they were removed
    ///   - delivered: the notifications that are showing (one may have been given just then)
    public mutating func beginSetting(pending: Set<String>, delivered: Set<String>, now: Date) {
        missing = []
        for reminder in scheduled {
            if delivered.contains(reminder.id) || (reminder.notifyAt <= now && !pending.contains(reminder.id)) {
                given.removeAll { $0.isSame(key: reminder.key, title: reminder.title, zman: reminder.zman) }
                given.append(reminder)
            } else {
                missing.append(reminder)
            }
        }
        scheduled = []
        given.removeAll { $0.zman < now.addingTimeInterval(-Self.keep) }
    }

    /// What to do with the reminder of this zman.
    public mutating func action(key: String, title: String, zman: Date, notifyAt: Date, now: Date) -> Action {
        if let index = given.firstIndex(where: { $0.isSame(key: key, title: title, zman: zman) }) {
            guard notifyAt > now else { return .skip }
            given[index].zman = zman
            return .correct(id: given[index].id)
        }
        if notifyAt > now { return .schedule }
        let wasMissed = zman > now.addingTimeInterval(-Self.late) && missing.contains { $0.isSame(key: key, title: title, zman: zman) }
        return wasMissed ? .giveNow : .skip
    }

    /// A reminder that was set.
    public mutating func add(_ reminder: Reminder) { scheduled.append(reminder) }
}
