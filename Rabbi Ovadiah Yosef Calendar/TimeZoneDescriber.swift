//
//  TimeZoneDescriber.swift
//  Rabbi Ovadiah Yosef Calendar
//

import Foundation

/// Describes a time zone in plain English or Hebrew: its offset from UTC, its daylight saving rules,
/// and the last and next clock change. A port of the Android app's TimeZoneDescriber.
/// Foundation has no transition rules, so the yearly rules are read from the clock changes of the next 28 years.
struct TimeZoneDescriber {

    private let hebrew: Bool
    private let zone: TimeZone
    private let locale: Locale

    static func describe(_ zone: TimeZone, hebrew: Bool) -> String {
        TimeZoneDescriber(hebrew: hebrew, zone: zone, locale: Locale(identifier: hebrew ? "he" : "en")).build()
    }

    private func tr(_ en: String, _ he: String) -> String {
        hebrew ? he : en
    }

    private struct Transition {
        let date: Date
        let offsetBefore: Int
        let offsetAfter: Int
        let standardBefore: Int
        let standardAfter: Int
    }

    private func transition(at date: Date) -> Transition {
        let before = date.addingTimeInterval(-1)
        return Transition(date: date,
                          offsetBefore: zone.secondsFromGMT(for: before),
                          offsetAfter: zone.secondsFromGMT(for: date),
                          standardBefore: zone.secondsFromGMT(for: before) - Int(zone.daylightSavingTimeOffset(for: before)),
                          standardAfter: zone.secondsFromGMT(for: date) - Int(zone.daylightSavingTimeOffset(for: date)))
    }

    private func next(after date: Date) -> Transition? {
        zone.nextDaylightSavingTimeTransition(after: date).map { transition(at: $0) }
    }

    private func previous(before date: Date) -> Transition? {
        var cursor = Date(timeIntervalSince1970: -2_208_988_800) // 1900
        var last: Date?
        while let found = zone.nextDaylightSavingTimeTransition(after: cursor), found < date {
            last = found
            cursor = found
        }
        return last.map { transition(at: $0) }
    }

    private func build() -> String {
        let now = Date()
        var text = ""
        let abbreviation = zone.abbreviation(for: now) ?? zone.identifier
        text += zone.identifier + (abbreviation == zone.identifier ? "" : " (" + abbreviation + ")") + "\n\n"
        text += tr("Right now: ", "כרגע: ") + offsetText(zone.secondsFromGMT(for: now))

        let previousChange = previous(before: now)
        let nextChange = next(after: now)
        if previousChange == nil && nextChange == nil {
            text += ".\n\n" + tr("This zone does not use daylight saving time and has no recorded changes.",
                                 "באזור זמן זה אין שעון קיץ ואין שינויים מתועדים.") + "\n"
            return text
        }

        text += ", "
        if zone.isDaylightSavingTime(for: now) {
            let standard = offsetShort(zone.secondsFromGMT(for: now) - Int(zone.daylightSavingTimeOffset(for: now)))
            text += tr("daylight saving time (standard time is " + standard + ")", "שעון קיץ (שעון חורף הוא " + standard + ")")
        } else {
            text += tr("standard time", "שעון חורף")
        }
        text += ".\n\n"

        let recurring = yearlyRules(after: now)
        if recurring.isEmpty {
            text += tr("Daylight saving time: ", "שעון קיץ: ") + (nextChange != nil
                ? tr("no fixed yearly pattern, changes are set one at a time.", "אין דפוס שנתי קבוע, השינויים נקבעים בנפרד.")
                : tr("not currently used.", "אינו בשימוש כעת.")) + "\n\n"
        } else {
            text += tr("Daylight saving time:", "שעון קיץ:") + "\n"
            for (rule, day) in recurring {
                let change = rule.offsetAfter - rule.offsetBefore
                let starts = rule.offsetAfter > rule.standardAfter
                text += "• " + (starts ? tr("Starts: ", "תחילה: ") : tr("Ends: ", "סיום: "))
                    + day + tr(" at ", " בשעה ") + timeText(localTimeBefore(rule))
                    + " – " + clocksText(change, past: false)
                    + tr(" (to ", " (ל-") + offsetShort(rule.offsetAfter) + ")\n"
            }
            text += "\n"
        }

        text += tr("Last change: ", "שינוי אחרון: ")
            + (previousChange.map { changeLine($0, past: true) } ?? tr("none recorded", "לא מתועד")) + "\n"
        text += tr("Next change: ", "השינוי הבא: ")
            + (nextChange.map { changeLine($0, past: false) } ?? tr("none scheduled", "אין שינוי מתוכנן")) + "\n"
        return text
    }

    /// The two yearly daylight saving changes, with the day each falls on, when every change in the next 28 years follows them.
    private func yearlyRules(after date: Date) -> [(Transition, String)] {
        var changes: [Transition] = []
        var cursor = date
        let end = date.addingTimeInterval(28 * 365.25 * 86400)
        while let change = next(after: cursor), change.date < end {
            changes.append(change)
            cursor = change.date
        }
        guard changes.count >= 50, changes.allSatisfy({ $0.standardBefore == $0.standardAfter }) else { return [] }
        let groups = Dictionary(grouping: changes) { change -> String in
            let local = localTimeBefore(change)
            return "\(local.month ?? 0)-\(local.weekday ?? 0)-\(local.hour ?? 0):\(local.minute ?? 0)-\(change.offsetAfter - change.offsetBefore)"
        }
        guard groups.count == 2 else { return [] }
        var rules: [(Transition, String)] = []
        for group in groups.values {
            guard let first = group.first, let day = ruleDay(group) else { return [] }
            rules.append((first, day))
        }
        return rules.sorted { month(of: $0.0) < month(of: $1.0) }
    }

    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = locale
        return calendar
    }

    /// The wall-clock date and time just before the change, as the rule states it.
    private func localTimeBefore(_ t: Transition) -> DateComponents {
        utcCalendar.dateComponents([.year, .month, .day, .weekday, .hour, .minute], from: t.date.addingTimeInterval(TimeInterval(t.offsetBefore)))
    }

    private func month(of t: Transition) -> Int {
        localTimeBefore(t).month ?? 0
    }

    /// The day one rule falls on over the years, e.g. "the second Sunday of March", "the last Sunday of October"
    /// or "the Friday on or after March 23"; nil if its days don't fit in one week of the month.
    private func ruleDay(_ group: [Transition]) -> String? {
        let calendar = utcCalendar
        let locals = group.map { localTimeBefore($0) }
        guard let first = locals.first, let monthNumber = first.month, let weekday = first.weekday else { return nil }
        let monthName = calendar.standaloneMonthSymbols[monthNumber - 1]
        let dayName = calendar.weekdaySymbols[weekday - 1]
        let days = locals.compactMap { $0.day }
        guard let minDay = days.min(), let maxDay = days.max(), maxDay - minDay <= 6 else { return nil }
        let isLast = locals.allSatisfy { local in
            let daysInMonth = calendar.date(from: local).flatMap { calendar.range(of: .day, in: .month, for: $0)?.count } ?? 31
            return (local.day ?? 0) + 7 > daysInMonth
        }
        if isLast {
            return tr("the last " + dayName + " of " + monthName, dayName + " האחרון של " + monthName)
        }
        if (minDay - 1) % 7 == 0 && minDay <= 22 {
            let n = (minDay - 1) / 7 + 1
            return tr("the " + ordinal(n) + " " + dayName + " of " + monthName, dayName + " " + ordinal(n) + " של " + monthName)
        }
        return tr("the " + dayName + " on or after " + monthName + " \(minDay)", dayName + " ב-\(minDay) ב" + monthName + " או אחריו")
    }

    private func timeText(_ local: DateComponents) -> String {
        let hour = local.hour ?? 0
        let minute = local.minute ?? 0
        if hebrew {
            return String(format: "%02d:%02d", hour, minute)
        }
        let h12 = hour % 12 == 0 ? 12 : hour % 12
        return String(format: "%d:%02d %@", h12, minute, hour < 12 ? "AM" : "PM")
    }

    /// E.g. "November 1, 2026 – daylight saving time ended (clocks went back 1 hour)".
    private func changeLine(_ t: Transition, past: Bool) -> String {
        let change = t.offsetAfter - t.offsetBefore
        let what: String
        if t.standardBefore != t.standardAfter {
            let from = offsetShort(t.standardBefore)
            let to = offsetShort(t.standardAfter)
            what = tr("standard time " + (past ? "changed" : "changes") + " from " + from + " to " + to,
                      "שעון החורף " + (past ? "השתנה" : "משתנה") + " מ-" + from + " ל-" + to)
        } else if change > 0 {
            what = tr("daylight saving time " + (past ? "started" : "starts"), "שעון הקיץ " + (past ? "התחיל" : "מתחיל"))
        } else {
            what = tr("daylight saving time " + (past ? "ended" : "ends"), "שעון הקיץ " + (past ? "הסתיים" : "מסתיים"))
        }
        return dateText(t) + " – " + what + " (" + clocksText(change, past: past) + ")"
    }

    private func dateText(_ t: Transition) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = hebrew ? "d 'ב'MMMM yyyy" : "MMMM d, yyyy"
        return formatter.string(from: t.date.addingTimeInterval(TimeInterval(t.offsetBefore)))
    }

    private func clocksText(_ change: Int, past: Bool) -> String {
        let amount = durationText(abs(change))
        if hebrew {
            return "השעון " + (change > 0 ? (past ? "התקדם " : "מתקדם ") : (past ? "חזר אחורה " : "חוזר אחורה ")) + hebrewBe(amount)
        }
        return "clocks " + (past ? "went " : "go ") + (change > 0 ? "forward " : "back ") + amount
    }

    /// "בשעה" / "בשעתיים" for words, "ב-5 שעות" when the amount starts with a digit.
    private func hebrewBe(_ amount: String) -> String {
        (amount.first?.isNumber ?? false) ? "ב-" + amount : "ב" + amount
    }

    private func ordinal(_ n: Int) -> String {
        switch n {
        case 1: return tr("first", "הראשון")
        case 2: return tr("second", "השני")
        case 3: return tr("third", "השלישי")
        case 4: return tr("fourth", "הרביעי")
        default: return hebrew ? "ה-\(n)" : "\(n)th"
        }
    }

    /// "UTC-5 (5 hours behind UTC)".
    private func offsetText(_ seconds: Int) -> String {
        let minutes = seconds / 60
        if minutes == 0 {
            return tr("UTC (the same as UTC time)", "UTC (זהה ל-UTC)")
        }
        let amount = durationText(abs(minutes) * 60)
        let relation = hebrew
            ? (minutes < 0 ? "מפגר אחרי UTC " : "מקדים את UTC ") + hebrewBe(amount)
            : amount + (minutes < 0 ? " behind" : " ahead of") + " UTC"
        return offsetShort(seconds) + " (" + relation + ")"
    }

    /// "UTC-5" or "UTC+5:30".
    private func offsetShort(_ seconds: Int) -> String {
        let minutes = seconds / 60
        if minutes == 0 {
            return "UTC"
        }
        let absMinutes = abs(minutes)
        return "UTC" + (minutes < 0 ? "-" : "+") + "\(absMinutes / 60)" + (absMinutes % 60 == 0 ? "" : String(format: ":%02d", absMinutes % 60))
    }

    private func durationText(_ seconds: Int) -> String {
        let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
        var parts: [String] = []
        if h > 0 {
            parts.append(hebrew ? (h == 1 ? "שעה" : h == 2 ? "שעתיים" : "\(h) שעות") : "\(h)" + (h == 1 ? " hour" : " hours"))
        }
        if m > 0 {
            parts.append(hebrew ? (m == 1 ? "דקה" : m == 2 ? "שתי דקות" : "\(m) דקות") : "\(m)" + (m == 1 ? " minute" : " minutes"))
        }
        if s > 0 {
            parts.append(hebrew ? (s == 1 ? "שנייה" : "\(s) שניות") : "\(s)" + (s == 1 ? " second" : " seconds"))
        }
        return parts.isEmpty ? tr("0 minutes", "0 דקות") : parts.joined(separator: " ")
    }
}
