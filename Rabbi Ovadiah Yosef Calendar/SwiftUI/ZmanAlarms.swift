//
//  ZmanAlarms.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Zman reminders that ring as an alarm (iOS 26 and later, AlarmKit). NotificationManager works out which alarms there should be, together with
//  the reminders; this sets them. On Shabbat and Yom Tov nobody can stop an alarm, so each one has a silent alarm a minute after it, which
//  takes its place on the locked phone.
//

import SwiftUI
#if canImport(AlarmKit)
import AlarmKit
import ActivityKit
import CryptoKit

@available(iOS 26.0, *)
enum ZmanAlarms {
    struct Metadata: AlarmMetadata {}

    static let silence: TimeInterval = 60
    /// The last byte of a silent alarm's id
    private static let silentMark: UInt8 = 0x51

    static var isDenied: Bool { AlarmManager.shared.authorizationState == .denied }

    /// Asks once; after that, gives the answer iOS has.
    static func requestAuthorization() async -> Bool {
        (try? await AlarmManager.shared.requestAuthorization()) == .authorized
    }

    /// Has NotificationManager set the alarms through here. Only the app does this: the widgets have no permission for alarms.
    static func register() {
        NotificationManager.setAlarms = { wanted in
            let result = Result()
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                result.set = await sync(wanted)
                done.signal()
            }
            // on NotificationManager's own queue, so the reminders that follow know which alarms are set
            return done.wait(timeout: .now() + 20) == .success ? result.set : []
        }
    }

    private final class Result: @unchecked Sendable {
        var set: [ZmanAlarm] = []
    }

    /// Sets the alarms that are missing and cancels the ones no longer wanted. Returns the alarms that are set, soonest first.
    private static func sync(_ wanted: [ZmanAlarm]) async -> [ZmanAlarm] {
        let manager = AlarmManager.shared
        guard manager.authorizationState == .authorized, let existing = try? manager.alarms else { return [] }
        let wanted = wanted.sorted { $0.date < $1.date }
        let wantedIDs = Set(wanted.flatMap { $0.stopsByItself ? [id($0, silent: false), id($0, silent: true)] : [id($0, silent: false)] })
        for alarm in existing where !wantedIDs.contains(alarm.id) && alarm.state == .scheduled && !silencesRingingAlarm(alarm) {
            try? manager.cancel(id: alarm.id)
        }

        let existingIDs = Set(existing.map(\.id))
        var set: [ZmanAlarm] = []
        for alarm in wanted {
            do {
                // the silent one first: on Shabbat, no alarm without it
                if alarm.stopsByItself, !existingIDs.contains(id(alarm, silent: true)) {
                    try await schedule(alarm, silent: true)
                }
                if !existingIDs.contains(id(alarm, silent: false)) {
                    try await schedule(alarm, silent: false)
                }
                set.append(alarm)
            } catch {
                if alarm.stopsByItself {
                    try? manager.cancel(id: id(alarm, silent: true))
                }
                print("Could not set the alarm for \(alarm.zman): \(error)")
                break // no room for more; the reminders of the rest come as notifications
            }
        }
        return set
    }

    /// A silent alarm whose alarm may be ringing now
    private static func silencesRingingAlarm(_ alarm: Alarm) -> Bool {
        guard alarm.id.uuid.15 == silentMark, case .fixed(let date)? = alarm.schedule else { return false }
        return date.addingTimeInterval(-silence) <= Date()
    }

    private static func schedule(_ alarm: ZmanAlarm, silent: Bool) async throws {
        let title = LocalizedStringResource(stringLiteral: alarm.title)
        let alert: AlarmPresentation.Alert
        if #available(iOS 26.1, *) {
            alert = AlarmPresentation.Alert(title: title)
        } else {
            alert = AlarmPresentation.Alert(title: title, stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.fill"))
        }
        _ = try await AlarmManager.shared.schedule(id: id(alarm, silent: silent), configuration: .alarm(
            schedule: .fixed(silent ? alarm.date.addingTimeInterval(silence) : alarm.date),
            attributes: AlarmAttributes<Metadata>(presentation: AlarmPresentation(alert: alert), tintColor: .blue),
            sound: silent ? .named("silence.caf") : .default))
    }

    /// The same alarm always has the same id, so it isn't set again each time the reminders are.
    private static func id(_ alarm: ZmanAlarm, silent: Bool) -> UUID {
        let hash = SHA256.hash(data: Data("\(alarm.zman)|\(Int(alarm.date.timeIntervalSince1970))|\(alarm.title)|\(alarm.stopsByItself)".utf8))
        var bytes = Array(hash.prefix(16))
        bytes[15] = silent ? silentMark : 0x4C
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}
#endif

/// The days of the week an alarm rings on, as the Clock app has it. No day: once, the next time the zman comes.
struct ZmanAlarmDaysView: View {
    let zmanName: String
    @Binding var days: Set<Int>

    static let symbols: [String] = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale.current
        return calendar.standaloneWeekdaySymbols
    }()

    static func summary(_ days: Set<Int>) -> String {
        if days.isEmpty { return "Once".localized() }
        if days.count == 7 { return "Every day".localized() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale.current
        return days.sorted().map { calendar.shortStandaloneWeekdaySymbols[$0 - 1] }.joined(separator: ", ")
    }

    var body: some View {
        Form {
            Section {
                ForEach(1...7, id: \.self) { day in
                    Button {
                        if days.contains(day) { days.remove(day) } else { days.insert(day) }
                    } label: {
                        HStack {
                            Text(verbatim: Self.symbols[day - 1]).foregroundColor(.primary)
                            Spacer()
                            if days.contains(day) {
                                Image(systemName: "checkmark").foregroundColor(.accentColor)
                            }
                        }
                    }
                    .accessibilityAddTraits(days.contains(day) ? .isSelected : [])
                }
            } footer: {
                Text("With no day chosen, the alarm rings once, the next time this zeman comes.")
            }
        }
        .navigationTitle(zmanName)
    }
}
