//
//  YearCalendar.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  A year of holidays, fasts and Shabbat times in the phone's calendar, in a calendar of the app's own, added and removed from the
//  location page. It belongs to the place it was added for: elsewhere (a trip), it is left as it is until the user moves it.
//

import SwiftUI
import EventKit
import KosherSwift
import ROYZmanimKit

enum YearCalendar {
    enum Kind: String, CaseIterable {
        case candleLighting, shabbatEnds, rabbeinuTam, holidays, fasts

        var title: LocalizedStringKey {
            switch self {
            case .candleLighting: return "Candle Lighting"
            case .shabbatEnds: return "End of Shabbat and Yom Tov"
            case .rabbeinuTam: return "Rabbeinu Tam"
            case .holidays: return "Holidays and Rosh Chodesh"
            case .fasts: return "Fasts"
            }
        }
    }

    enum Failure: Error { case notAllowed, noPlace, noTimes, notSaved }

    /// The place the calendar is for, and how it was last made.
    struct Record: Codable {
        var calendarID: String
        var placeName: String
        var latitude: Double
        var longitude: Double
        var timeZone: String
        var inIsrael: Bool
        var settings: String
        var madeAt: Date

        var place: KnownPlace {
            KnownPlace(name: placeName, latitude: latitude, longitude: longitude, timeZone: TimeZone(identifier: timeZone) ?? .current, followsDevice: false)
        }
    }

    struct Event: Hashable {
        let title: String
        let start: Date
        let end: Date
        let isAllDay: Bool
    }

    static let calendarTitle = "Zemaneh Yosef"
    /// In the notes of the app's events: anything else someone puts in this calendar is left alone.
    private static let mark = "Zemaneh Yosef"
    private static let recordKey = "yearCalendar"
    private static let hiddenKindsKey = "yearCalendarHiddenKinds"
    private static let daysAhead = 366
    /// Made again this often (it takes a fraction of a second, and only what changed is written): there is always a year ahead, and
    /// the coming days follow the weather as the app's own times do.
    private static let madeAgainAfter: TimeInterval = 86400

    private static let queue = DispatchQueue(label: "YearCalendar", qos: .utility)
    private static let store = EKEventStore()
    private static var defaults: UserDefaults { UserDefaults.getMyUserDefaults() }

    static var record: Record? {
        get { defaults.data(forKey: recordKey).flatMap { try? JSONDecoder().decode(Record.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: recordKey) }
    }

    static var kinds: Set<Kind> {
        get {
            let hidden = defaults.stringArray(forKey: hiddenKindsKey) ?? []
            return Set(Kind.allCases.filter { !hidden.contains($0.rawValue) })
        }
        set { defaults.set(Kind.allCases.filter { !newValue.contains($0) }.map(\.rawValue), forKey: hiddenKindsKey) }
    }

    // MARK: Access

    static var isAllowed: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        if #available(iOS 17.0, *) { return status == .fullAccess }
        return status == .authorized
    }

    /// Finding its own events again to update them takes full access.
    private static func requestAccess() async -> Bool {
        if #available(iOS 17.0, *) {
            return (try? await store.requestFullAccessToEvents()) ?? false
        }
        return (try? await store.requestAccess(to: .event)) ?? false
    }

    // MARK: Adding, updating and removing

    /// Whether the app is now where the calendar is for.
    static func isHere(_ record: Record) -> Bool {
        guard let place = KnownPlace.saved(in: defaults), record.inIsrael == defaults.bool(forKey: "inIsrael") else { return false }
        return CLLocation(latitude: place.latitude, longitude: place.longitude)
            .distance(from: CLLocation(latitude: record.latitude, longitude: record.longitude)) < 5000
    }

    /// Adds the calendar for the place the app shows now, or moves it here.
    static func add() async throws {
        guard let place = KnownPlace.saved(in: defaults) else { throw Failure.noPlace }
        guard await requestAccess() else { throw Failure.notAllowed }
        try await onQueue {
            store.refreshSourcesIfNecessary()
            let calendar = try ownCalendar() ?? newCalendar()
            try write(to: calendar, Record(calendarID: calendar.calendarIdentifier, placeName: place.name, latitude: place.latitude,
                                           longitude: place.longitude, timeZone: place.timeZone.identifier,
                                           inIsrael: defaults.bool(forKey: "inIsrael"), settings: "", madeAt: Date()))
        }
    }

    /// Makes the calendar again if a setting it depends on has changed, or a day has passed. Not on a trip, and not if the user
    /// removed the calendar in the Calendar app.
    static func updateIfNeeded(force: Bool = false) {
        queue.async { try? update(force: force) }
    }

    static func updateNow() async throws {
        guard isAllowed else { throw Failure.notAllowed }
        try await onQueue { try update(force: true) }
    }

    static func remove() async throws {
        guard isAllowed else { throw Failure.notAllowed }
        try await onQueue {
            if let calendar = ownCalendar() {
                try store.removeCalendar(calendar, commit: true)
            }
            record = nil
        }
    }

    /// Whether the calendar is there: it may have been removed in the Calendar app.
    static func exists() async -> Bool {
        guard isAllowed, record != nil else { return false }
        return (try? await onQueue { ownCalendar() != nil }) ?? false
    }

    private static func onQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }

    private static func update(force: Bool) throws {
        guard let record, isAllowed, isHere(record) else { return }
        guard force || record.settings != settings(for: record) || Date().timeIntervalSince(record.madeAt) > madeAgainAfter else { return }
        guard let calendar = ownCalendar() else { return }
        try write(to: calendar, record)
    }

    // MARK: The phone's calendar

    /// The app's calendar: by its id, or by its name if iCloud gave it another id or another device made it.
    private static func ownCalendar() -> EKCalendar? {
        if let id = record?.calendarID, let calendar = store.calendar(withIdentifier: id) { return calendar }
        return store.calendars(for: .event).first { $0.title == calendarTitle && $0.allowsContentModifications }
    }

    /// Beside the user's default calendar if its account allows new calendars (Google's don't), else iCloud's or the phone's own.
    private static func newCalendar() throws -> EKCalendar {
        let preferred = store.defaultCalendarForNewEvents?.source
        let order: [EKSourceType] = [.calDAV, .local]
        let others = store.sources.filter { order.contains($0.sourceType) }
            .sorted { order.firstIndex(of: $0.sourceType)! < order.firstIndex(of: $1.sourceType)! }
        for source in [preferred].compactMap({ $0 }) + others {
            let calendar = EKCalendar(for: .event, eventStore: store)
            calendar.title = calendarTitle
            calendar.cgColor = UIColor.systemBlue.cgColor
            calendar.source = source
            if (try? store.saveCalendar(calendar, commit: true)) != nil { return calendar }
        }
        throw Failure.notSaved
    }

    /// Brings the calendar in line with the year ahead. Past days are left; what hasn't changed isn't touched.
    private static func write(to calendar: EKCalendar, _ record: Record) throws {
        let wanted = Set(events(for: record))
        guard !wanted.isEmpty || kinds.isEmpty else { throw Failure.noTimes }
        let place = record.place
        var civil = Calendar(identifier: .gregorian)
        civil.timeZone = place.timeZone
        let today = civil.startOfDay(for: Date())
        let predicate = store.predicateForEvents(withStart: today, end: today.addingTimeInterval(3 * 365 * 86400), calendars: [calendar])
        do {
            var there: Set<Event> = []
            for old in store.events(matching: predicate) where old.notes?.contains(mark) == true {
                let event = Event(title: old.title ?? "", start: old.startDate, end: old.isAllDay ? old.startDate : old.endDate, isAllDay: old.isAllDay)
                let same = old.isAllDay
                    ? wanted.first { $0.isAllDay && $0.title == event.title && isSameDay($0.start, old.startDate) && isSameDay($0.end, old.endDate) }
                    : wanted.contains(event) && old.location == place.name ? event : nil
                if let same, there.insert(same).inserted { continue }
                if !old.isAllDay && old.startDate < today { continue } // it began before today
                try store.remove(old, span: .thisEvent, commit: false)
            }
            for event in wanted.subtracting(there) {
                let new = EKEvent(eventStore: store)
                new.calendar = calendar
                new.title = event.title
                new.isAllDay = event.isAllDay
                if !event.isAllDay {
                    new.timeZone = place.timeZone
                    new.location = place.name
                }
                new.startDate = event.start
                new.endDate = event.end
                new.availability = .free
                new.notes = event.isAllDay ? "Starts the evening before.".localized() + "\n" + mark : mark
                try store.save(new, span: .thisEvent, commit: false)
            }
            try store.commit()
        } catch {
            store.reset()
            throw Failure.notSaved
        }
        var record = record
        record.calendarID = calendar.calendarIdentifier
        record.settings = settings(for: record)
        record.madeAt = Date()
        self.record = record
    }

    /// All-day events have no time zone: their days are the phone's.
    private static func isSameDay(_ first: Date, _ second: Date) -> Bool {
        Calendar.current.isDate(first, inSameDayAs: second)
    }

    // MARK: The year's events

    /// Everything the events depend on besides the day.
    private static func settings(for record: Record) -> String {
        let keys = ["LuachAmudeiHoraah", "overrideAHEndShabbatTime", "endOfShabbatOpinion", "overrideRTZman", "candleLightingOffset", "shabbatOffset",
                    "useElevation", "isZmanimInHebrew", "isZmanimEnglishTranslated", "isZmanimAmericanized",
                    ZmanimDataSwitch.useRefractionData, ZmanimDataSwitch.useHazeTzet, ZmanimDataSwitch.refrHumidity]
        var parts = keys.map { key in defaults.object(forKey: key).map { "\($0)" } ?? "-" }
        parts.append("\(AppLaunch.geoLocation(of: record.place, defaults).elevation)")
        parts.append(kinds.map(\.rawValue).sorted().joined(separator: ","))
        parts.append(Locale.isHebrewLocale() ? "he" : "en")
        return parts.joined(separator: "|")
    }

    private static func events(for record: Record) -> [Event] {
        let kinds = kinds, defaults = defaults, names = ZmanimTimeNames(defaults: defaults)
        let zmanimCalendar = ROYZmanim.calendar(geoLocation: AppLaunch.geoLocation(of: record.place, defaults), defaults: defaults)
        var civil = Calendar(identifier: .gregorian)
        civil.timeZone = record.place.timeZone.corrected()
        let day = JewishCalendar(workingDate: Date(), timezone: civil.timeZone, inIsrael: record.inIsrael, useModernHolidays: true)
        guard let noon = civil.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) else { return [] }

        var events: [Event] = []
        /// Holidays of several days are one event: the days so far of the holiday and of the Rosh Chodesh being gone through
        var open: [(title: String, first: Date, last: Date)?] = [nil, nil]
        var fastStart: Date? // Tisha B'Av's, the evening before
        func close(_ index: Int) {
            guard let holiday = open[index] else { return }
            events.append(Event(title: holiday.title, start: holiday.first, end: holiday.last, isAllDay: true))
            open[index] = nil
        }
        /// The start of this day on the phone, which is what all-day events go by
        func phoneDay(_ date: Date) -> Date {
            Calendar.current.date(from: civil.dateComponents([.year, .month, .day], from: date)) ?? date
        }

        // from before today, so that a holiday (or Tisha B'Av) that has already begun keeps its beginning
        for offset in -10..<daysAhead {
            guard let date = civil.date(byAdding: .day, value: offset, to: noon) else { break }
            day.workingDate = date
            if kinds.contains(.holidays) {
                for (index, title) in [holiday(day), roshChodesh(day)].enumerated() {
                    if let title, open[index]?.title == title {
                        open[index]?.last = phoneDay(date)
                    } else {
                        close(index)
                        if let title { open[index] = (title, phoneDay(date), phoneDay(date)) }
                    }
                }
            }

            let isForbidden = day.isAssurBemelacha(), isForbiddenTomorrow = day.tomorrow().isAssurBemelacha()
            let isFast = day.isRegularTaanis(), isErevTishaBav = day.tomorrow().isTishaBav()
            guard offset >= 0 && (isForbidden || isForbiddenTomorrow || isFast) || offset >= -1 && isErevTishaBav else { continue }
            zmanimCalendar.workingDate = date
            let entries = ZmanimFactory.addZmanim(list: [], defaults: defaults, zmanimCalendar: zmanimCalendar, jewishCalendar: day, isForWeeklyZmanim: true)
            func time(_ type: ZmanListEntryType) -> Date? {
                entries.first { $0.type == type }.flatMap { $0.zman?.shownMinute(secondTreatment: $0.secondTreatment) }
            }
            func add(_ title: String, _ type: ZmanListEntryType) {
                guard let time = time(type) else { return }
                events.append(Event(title: title.trimmingCharacters(in: .whitespaces), start: time, end: time, isAllDay: false))
            }
            if isErevTishaBav { fastStart = time(.fastStartsTishaBavZman) }
            guard offset >= 0 else { continue }
            if isForbiddenTomorrow && kinds.contains(.candleLighting) {
                add(names.getCandleLightingString(), .candlelightingZman)
            }
            if isForbidden && !isForbiddenTomorrow {
                if kinds.contains(.shabbatEnds), let title = entries.first(where: { $0.type == .shabbatChagEndsZman })?.title {
                    add(title, .shabbatChagEndsZman)
                }
                if kinds.contains(.rabbeinuTam) { add(names.getRTString(), .rabbenuTamZman) }
            }
            if isFast && kinds.contains(.fasts), let end = time(.fastEndsZman),
               let start = day.isTishaBav() ? fastStart : time(.fastStartsNonTishaBavZman) {
                events.append(Event(title: day.yomTovAsString(), start: start, end: end, isAllDay: false))
            }
        }
        close(0)
        close(1)
        let today = phoneDay(noon)
        return events.filter { !$0.isAllDay || $0.end >= today }
    }

    /// The holiday of a day, without the fasts and the days before holidays.
    private static func holiday(_ day: JewishCalendar) -> String? {
        let before = [JewishCalendar.EREV_PESACH, JewishCalendar.EREV_SHAVUOS, JewishCalendar.EREV_ROSH_HASHANA,
                      JewishCalendar.EREV_YOM_KIPPUR, JewishCalendar.EREV_SUCCOS]
        guard !day.isRegularTaanis(), !before.contains(day.getYomTovIndex()), !day.isRoshChodesh() || day.isChanukah() else { return nil }
        let name = day.yomTovAsString()
        return name.isEmpty ? nil : name
    }

    private static func roshChodesh(_ day: JewishCalendar) -> String? {
        guard day.isRoshChodesh() else { return nil }
        return day.getRoshChodeshOrErevRoshChodesh().replacingOccurrences(of: " (1)", with: "").replacingOccurrences(of: " (2)", with: "")
    }
}

// MARK: - The page

struct YearCalendarView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var record = YearCalendar.record
    @State private var kinds = YearCalendar.kinds
    @State private var isAdded = false
    @State private var isWorking = false
    @State private var asksToRemove = false
    @State private var isDenied = false
    @State private var hasFailed = false

    private var placeHere: String {
        KnownPlace.saved(in: UserDefaults.getMyUserDefaults())?.name ?? ""
    }
    private var isHere: Bool { record.map(YearCalendar.isHere) ?? true }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Text("Adds a calendar named Zemaneh Yosef to your phone's calendars, with the holidays and Shabbat times of the coming year. The app keeps it up to date, and changes none of your other calendars.")
                        .font(.subheadline)
                }

                Section {
                    ForEach(YearCalendar.Kind.allCases, id: \.self) { kind in
                        Toggle(kind.title, isOn: Binding(
                            get: { kinds.contains(kind) },
                            set: { isOn in
                                if isOn { kinds.insert(kind) } else { kinds.remove(kind) }
                                YearCalendar.kinds = kinds
                                if isAdded && isHere { run { try await YearCalendar.updateNow() } }
                            }
                        ))
                    }
                }
                .disabled(isWorking || isAdded && !isHere)

                Section {
                    if !isAdded {
                        button("Add to Calendar", icon: "calendar.badge.plus") { try await YearCalendar.add() }
                            .disabled(kinds.isEmpty || isWorking)
                    } else if isHere {
                        button("Update Now", icon: "arrow.clockwise") { try await YearCalendar.updateNow() }
                    } else {
                        button("Use \(placeHere) instead", icon: "mappin.and.ellipse") { try await YearCalendar.add() }
                    }
                    if isAdded {
                        Button(role: .destructive) {
                            asksToRemove = true
                        } label: {
                            Label("Remove from Calendar", systemImage: "trash")
                        }
                        .disabled(isWorking)
                        .confirmationDialog("Remove the Zemaneh Yosef calendar and everything in it?", isPresented: $asksToRemove, titleVisibility: .visible) {
                            Button("Remove from Calendar", role: .destructive) {
                                run { try await YearCalendar.remove() }
                            }
                            Button("Cancel", role: .cancel) {}
                        }
                    }
                } footer: {
                    if isWorking {
                        HStack {
                            ProgressView()
                            Text("Working out the year's times…")
                        }
                    } else if isAdded, let record {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("The times are for \(record.placeName).")
                            if !isHere {
                                Text("You are somewhere else now, so they are left as they are.")
                            }
                            Text("Last updated: \(record.madeAt.formatted(date: .abbreviated, time: .shortened))")
                        }
                    } else {
                        Text("The times are for \(placeHere).")
                    }
                }
            }
            .navigationTitle("Year Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Dismiss") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .task { isAdded = await YearCalendar.exists() }
        .alert("The app can't use your calendars", isPresented: $isDenied) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("To add the times and keep them up to date, allow full access to calendars for this app in Settings.")
        }
        .alert("The calendar could not be changed", isPresented: $hasFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    private func button(_ title: LocalizedStringKey, icon: String, _ work: @escaping () async throws -> Void) -> some View {
        Button {
            run(work)
        } label: {
            Label(title, systemImage: icon)
        }
        .disabled(isWorking)
    }

    private func run(_ work: @escaping () async throws -> Void) {
        guard !isWorking else { return }
        isWorking = true
        Task { @MainActor in
            do {
                try await work()
            } catch YearCalendar.Failure.notAllowed {
                isDenied = true
            } catch {
                hasFailed = true
            }
            record = YearCalendar.record
            isAdded = await YearCalendar.exists()
            isWorking = false
        }
    }
}
