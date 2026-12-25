//
//  DayWidgets.swift
//  Rabbi Ovadiah Yosef Calendar Widget
//
//  The day's limudim, the count of the Omer, and when the next Shabbat or Yom Tov starts and ends. Tapping one opens its page.
//

import WidgetKit
import AppIntents
import SwiftUI
import KosherSwift
import ROYZmanimKit

// MARK: - What they share

struct DayWidgetEntry<Content>: TimelineEntry {
    let date: Date
    let content: Content
    let timezone: TimeZone
}

/// What a widget shows, worked out for a moment of the place's day.
protocol DayWidgetContent {
    /// For the gallery and while loading
    static var sample: Self { get }
    init(at date: Date, zmanimCalendar: ROYZmanimCalendar)
    /// When this gives way to something else; each day starts anew in any case.
    var changesAt: Date? { get }
}

struct DayWidgetProvider<Content: DayWidgetContent>: TimelineProvider {
    func placeholder(in context: Context) -> DayWidgetEntry<Content> {
        DayWidgetEntry(date: Date(), content: .sample, timezone: .current)
    }

    func getSnapshot(in context: Context, completion: @escaping (DayWidgetEntry<Content>) -> ()) {
        if context.isPreview && Content.self == OmerContent.self { // most of the year there is no count to show in the gallery
            completion(placeholder(in: context))
            return
        }
        getZmanimCalendarWithLocation(loadData: false) { zmanimCalendar in // a snapshot must be quick: the stored data
            let now = Date()
            completion(DayWidgetEntry(date: now, content: Content(at: now, zmanimCalendar: zmanimCalendar), timezone: zmanimCalendar.geoLocation.timeZone))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DayWidgetEntry<Content>>) -> ()) {
        let deadline = Date().addingTimeInterval(25)
        getZmanimCalendarWithLocation() { zmanimCalendar in
            let timezone = zmanimCalendar.geoLocation.timeZone
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timezone
            let now = Date()
            let nextMidnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(3600)

            // the rest of today in one go, so that a change is shown on time without asking iOS for another update
            var entries = [DayWidgetEntry(date: now, content: Content(at: now, zmanimCalendar: zmanimCalendar), timezone: timezone)]
            while let next = entries.last?.content.changesAt, next > entries[entries.count - 1].date, next < nextMidnight, entries.count < 10 {
                entries.append(DayWidgetEntry(date: next, content: Content(at: next, zmanimCalendar: zmanimCalendar), timezone: timezone))
            }
            let refresh = min(nextMidnight, ROYZmanim.timelineRefreshDate(geoLocation: zmanimCalendar.geoLocation))
            completeAfterNotificationsAreSet(by: deadline) {
                completion(Timeline(entries: entries, policy: .after(refresh)))
            }
        }
    }
}

/// The Jewish day of a moment: from sunset on, the next one, as on the app's own pages.
private func jewishDay(at date: Date, _ zmanimCalendar: ROYZmanimCalendar) -> (day: JewishCalendar, sunset: Date?) {
    let day = getJewishCalendar(timezone: zmanimCalendar.geoLocation.timeZone)
    day.workingDate = date
    zmanimCalendar.workingDate = date
    let sunset = zmanimCalendar.getSunset()
    if let sunset, date >= sunset { day.forward() }
    return (day, sunset)
}

private func hebrewDateText(_ day: JewishCalendar) -> String {
    let formatter = HebrewDateFormatter().withCorrectEnglishMonths()
    formatter.hebrewFormat = Locale.isHebrewLocale()
    return formatter.format(jewishCalendar: day)
}

private extension View {
    /// Shrinks to stay on one line.
    func oneLine(_ scale: CGFloat = 0.6) -> some View {
        lineLimit(1).minimumScaleFactor(scale)
    }
}

private struct DayWidgetHeader: View {
    let title: String
    var detail = ""

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.subheadline.bold())
            if !detail.isEmpty {
                Spacer(minLength: 4)
                Text(detail).font(.caption).foregroundColor(.secondary)
            }
        }
        .oneLine()
    }
}

// MARK: - Limudim

struct LimudimContent: DayWidgetContent {
    let hebrewDate: String
    let limudim: [(title: String, text: String)]
    let changesAt: Date?

    static let sample = LimudimContent(at: Date())

    /// The day of a date, without a place.
    private init(at date: Date) {
        self.init(day: JewishCalendar(workingDate: date, timezone: .current), changesAt: nil)
    }

    init(at date: Date, zmanimCalendar: ROYZmanimCalendar) {
        let (day, sunset) = jewishDay(at: date, zmanimCalendar)
        self.init(day: day, changesAt: sunset)
    }

    private init(day: JewishCalendar, changesAt: Date?) {
        hebrewDate = hebrewDateText(day)
        limudim = day.dailyLimudim().compactMap { limud in
            // "Daf Yomi: ..."; on a day without a Yerushalmi there is only a title
            guard let colon = limud.title.range(of: ": ") else { return nil }
            return (String(limud.title[..<colon.lowerBound]),
                    limud.title[colon.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: ", "))
        }
        self.changesAt = changesAt
    }
}

struct LimudimWidgetView: View {
    let content: LimudimContent
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if #available(iOSApplicationExtension 16.0, *), family.isLockScreen {
            lockScreenBody
        } else if family == .systemSmall {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(content.limudim, id: \.title) { limud in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(limud.title).font(.system(size: 10)).foregroundColor(.secondary).oneLine()
                        Text(limud.text).font(.system(size: 14, weight: .semibold)).oneLine(0.5)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            VStack(spacing: 4) {
                DayWidgetHeader(title: "Limudim".localized(), detail: content.hebrewDate)
                ForEach(content.limudim, id: \.title) { limud in
                    Divider()
                    HStack {
                        Text(limud.title).font(.system(size: 13)).foregroundColor(.secondary).lineLimit(1).layoutPriority(1)
                        Spacer(minLength: 8)
                        Text(limud.text).font(.system(size: 14, weight: .semibold)).oneLine(0.5)
                    }
                }
            }
        }
    }

    @available(iOSApplicationExtension 16.0, *)
    @ViewBuilder
    private var lockScreenBody: some View {
        if family == .accessoryInline {
            Text(content.limudim.first?.text ?? "")
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(content.limudim.prefix(3), id: \.title) { limud in
                    Text(limud.text)
                        .font(limud.title == content.limudim.first?.title ? .headline : .body)
                        .widgetAccentable(limud.title == content.limudim.first?.title)
                        .oneLine()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct LimudimWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "limudim", provider: DayWidgetProvider<LimudimContent>()) { entry in
            LimudimWidgetView(content: entry.content)
                .widgetBackground(backgroundView: EmptyView())
                .widgetURL(WidgetPage.limudim)
        }
        .supportedFamilies(familiesWithLockScreen([.systemSmall, .systemMedium], circular: false))
        .configurationDisplayName("Limudim".localized())
        .description("The day's Daf Yomi, Yerushalmi, Mishna and Halacha.".localized())
    }
}

// MARK: - The Omer

struct OmerContent: DayWidgetContent {
    /// The day counted last night; nil outside the Omer
    var day: Int?
    /// The count of the coming night, or of this one until its time comes
    var tonight: (day: Int, from: String)?
    /// Outside the Omer: the date of the next first night
    var startsOn = ""
    var changesAt: Date?
    /// The night of `day`, and whether "I counted" was pressed for it
    var night: OmerCount.Night?
    var isCounted = false

    static let sample = OmerContent(day: 33, tonight: (34, Locale.isHebrewLocale() ? "20:15" : "8:15 PM"))

    private init(day: Int?, tonight: (day: Int, from: String)?) {
        self.day = day
        self.tonight = tonight
    }

    init(at date: Date, zmanimCalendar: ROYZmanimCalendar) {
        let timezone = zmanimCalendar.geoLocation.timeZone, defaults = UserDefaults.getMyUserDefaults()
        let today = getJewishCalendar(timezone: timezone)
        today.workingDate = date
        zmanimCalendar.workingDate = date
        // the night's count is said from tzeit on; until then the last one stands
        let tzeit = zmanimCalendar.getTzeitHacochavim(defaults: defaults)
        let count = { (day: JewishCalendar) -> Int? in day.getDayOfOmer() > 0 ? day.getDayOfOmer() : nil }
        if let tzeit, date >= tzeit {
            day = count(today.tomorrow())
        } else {
            day = count(today)
            changesAt = tzeit
            if let next = count(today.tomorrow()), let tzeit {
                tonight = (next, tzeit.format(defaults: defaults, timezone: timezone, secondTreatment: .roundLater))
            }
        }
        if let day {
            let night = OmerCount.Night(year: today.getJewishYear(), day: day) // the whole Omer is in one Jewish year
            self.night = night
            isCounted = OmerCount.isCounted(night)
        }
        guard day == nil && tonight == nil else { return }
        let search = today.copy()
        for _ in 0..<400 where count(search.tomorrow()) != 1 { search.forward() }
        let formatter = DateFormatter()
        formatter.timeZone = timezone
        formatter.setLocalizedDateFormatFromTemplate("dMMMM")
        startsOn = formatter.string(from: search.workingDate)
    }

    var tonightText: String? {
        tonight.map { String(format: "Tonight: day %lld, from %@".localized(), $0.day, $0.from) }
    }
    var startsText: String { String(format: "Starts on the night of %@".localized(), startsOn) }
    /// Whether there is a count to open in the siddur: tonight's, or after its time the one shown (not on the last day, or outside the Omer).
    var canBeCounted: Bool { tonight != nil || day != nil && changesAt == nil }
    /// The words of the count
    var words: String? {
        day.flatMap { NotificationManager.omerCounts.indices.contains($0 - 1) ? String(NotificationManager.omerCounts[$0 - 1].dropLast()) : nil }
    }
}

/// "I counted" in the widget
@available(iOS 17.0, *)
struct OmerCountedIntent: AppIntent {
    static let title: LocalizedStringResource = "I counted"
    static let isDiscoverable = false

    @Parameter(title: "Night")
    var night: String

    init() {}
    init(_ night: OmerCount.Night) { self.night = night.key }

    func perform() async throws -> some IntentResult {
        if let night = OmerCount.Night(key: night) { OmerCount.markCounted(night) }
        return .result() // iOS then makes the widget's timeline again
    }
}

/// The button, or after it was pressed a check mark. Before iOS 17 a widget can't have buttons, so there only the check mark.
private struct OmerCountedButton: View {
    let content: OmerContent

    var body: some View {
        if content.isCounted {
            Label("Counted".localized(), systemImage: "checkmark.circle.fill").font(.caption.bold()).oneLine()
        } else if #available(iOSApplicationExtension 17.0, *), let night = content.night {
            Button(intent: OmerCountedIntent(night)) {
                Text("I counted".localized()).font(.caption.bold()).oneLine()
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .tint(.primary)
        }
    }
}

struct OmerWidgetView: View {
    let content: OmerContent
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if #available(iOSApplicationExtension 16.0, *), family.isLockScreen {
            lockScreenBody
        } else if let day = content.day {
            if family == .systemSmall {
                VStack(spacing: 2) {
                    DayWidgetHeader(title: "Sefirat HaOmer".localized())
                    number(day, size: 48)
                    OmerCountedButton(content: content)
                    if let tonight = content.tonightText {
                        Text(tonight).font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7)
                    }
                }
            } else {
                HStack(spacing: 16) {
                    VStack(spacing: 4) {
                        number(day, size: 60)
                        OmerCountedButton(content: content)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        DayWidgetHeader(title: "Sefirat HaOmer".localized())
                        Text(content.words ?? "")
                            .font(.system(size: 17))
                            .lineLimit(3)
                            .minimumScaleFactor(0.7)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .environment(\.layoutDirection, .leftToRight)
                        if let tonight = content.tonightText {
                            Text(tonight).font(.caption).foregroundColor(.secondary).oneLine()
                        }
                    }
                }
            }
        } else {
            VStack(spacing: 8) {
                DayWidgetHeader(title: "Sefirat HaOmer".localized())
                Text(content.tonightText ?? content.startsText)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.7)
            }
        }
    }

    private func number(_ day: Int, size: CGFloat) -> some View {
        Text("\(day)").font(.system(size: size, weight: .bold, design: .rounded)).oneLine()
    }

    @available(iOSApplicationExtension 16.0, *)
    @ViewBuilder
    private var lockScreenBody: some View {
        let dayText = content.day.map { String(format: "Day %lld of the Omer".localized(), $0) }
        switch family {
        case .accessoryCircular:
            // the ring fills up over the 49 days
            Gauge(value: Double(content.day ?? 0), in: 0...49) {
                Text("Omer".localized())
            } currentValueLabel: {
                Text(content.day.map(String.init) ?? "–")
            }
            .gaugeStyle(.accessoryCircular)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 0) {
                Text(dayText ?? "Sefirat HaOmer".localized()).font(.headline).widgetAccentable().oneLine()
                Text(content.tonightText ?? (dayText == nil ? content.startsText : "")).lineLimit(2).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default: // .accessoryInline
            Text(dayText ?? content.tonightText ?? content.startsText)
        }
    }
}

struct OmerWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "omer", provider: DayWidgetProvider<OmerContent>()) { entry in
            OmerWidgetView(content: entry.content)
                .widgetBackground(backgroundView: EmptyView())
                .widgetURL(entry.content.canBeCounted ? WidgetPage.omer : WidgetPage.zmanim)
        }
        .supportedFamilies(familiesWithLockScreen([.systemSmall, .systemMedium]))
        .configurationDisplayName("Sefirat HaOmer".localized())
        .description("The day of the Omer, and when to count the next one.".localized())
    }
}

// MARK: - Shabbat and Yom Tov

struct ShabbatTimesContent: DayWidgetContent {
    struct Time {
        let title: String
        let weekday: String
        let time: String
        let date: Date
    }

    /// "Shabbat", or "Pesach / Shabbat"
    let occasion: String
    let parasha: String
    /// What is still ahead: the next candle lighting only (the one after it takes its place once it has passed), the end and Rabbenu Tam
    let times: [Time]
    var changesAt: Date? { times.first?.date }

    static let sample: ShabbatTimesContent = {
        let hebrew = Locale.isHebrewLocale()
        return ShabbatTimesContent(occasion: "Shabbat".localized(), parasha: "בראשית", times: [
            Time(title: "Candle Lighting".localized(), weekday: hebrew ? "יום ו׳" : "Fri", time: hebrew ? "18:00" : "6:00 PM", date: Date()),
            Time(title: hebrew ? "צאת שבת" : "Shabbat Ends", weekday: hebrew ? "שבת" : "Sat", time: hebrew ? "19:00" : "7:00 PM", date: Date())
        ])
    }()

    private init(occasion: String, parasha: String, times: [Time]) {
        self.occasion = occasion
        self.parasha = parasha
        self.times = times
    }

    init(at date: Date, zmanimCalendar: ROYZmanimCalendar) {
        let defaults = UserDefaults.getMyUserDefaults(), names = ZmanimTimeNames(defaults: defaults)
        let timezone = zmanimCalendar.geoLocation.timeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let weekday = DateFormatter()
        weekday.timeZone = timezone
        weekday.setLocalizedDateFormatFromTemplate("EEE")
        let parashaFormatter = HebrewDateFormatter()
        parashaFormatter.hebrewFormat = true

        let day = getJewishCalendar(timezone: timezone)
        var occasions: [String] = [], parasha = "", times: [Time] = []
        // from three days back: a Yom Tov next to Shabbat may have begun then
        for offset in -3..<11 {
            guard let working = calendar.date(byAdding: .day, value: offset, to: date) else { continue }
            day.workingDate = working
            let isForbidden = day.isAssurBemelacha(), isForbiddenTomorrow = day.tomorrow().isAssurBemelacha()
            guard isForbidden || isForbiddenTomorrow else { continue }
            zmanimCalendar.workingDate = working
            let zmanim = ZmanimFactory.addZmanim(list: [], defaults: defaults, zmanimCalendar: zmanimCalendar, jewishCalendar: day, isForWeeklyZmanim: true)
            func add(_ type: ZmanListEntryType, title: String? = nil) {
                guard let zman = zmanim.first(where: { $0.type == type }), let time = zman.zman, time > date else { return }
                times.append(Time(title: title ?? zman.title, weekday: weekday.string(from: time),
                                  time: time.format(defaults: defaults, timezone: timezone, secondTreatment: zman.secondTreatment), date: time))
            }
            if isForbidden {
                if day.isYomTovAssurBemelacha() {
                    let name = day.yomTovAsString()
                    if let index = occasions.firstIndex(where: { name.contains($0) }) {
                        occasions[index] = name // the same, or "Shemini Atzeret & Simchat Torah" after "Shemini Atzeret"
                    } else {
                        occasions.append(name)
                    }
                }
                if day.getDayOfWeek() == 7 {
                    occasions.append("Shabbat".localized())
                    parasha = parashaFormatter.formatParshah(parsha: day.getParshah())
                }
            }
            if isForbiddenTomorrow && times.isEmpty { add(.candlelightingZman, title: names.getCandleLightingString()) }
            if isForbidden && !isForbiddenTomorrow {
                add(.shabbatChagEndsZman)
                add(.rabbenuTamZman, title: names.getRTString())
                if !times.isEmpty { break }
                occasions = [] // this one is over
                parasha = ""
            }
        }
        self.init(occasion: occasions.joined(separator: " / "), parasha: parasha, times: times)
    }
}

struct ShabbatTimesWidgetView: View {
    let content: ShabbatTimesContent
    @Environment(\.widgetFamily) private var family
    /// The names of the zmanim may be in Hebrew while the phone is in English.
    private var isHebrew: Bool { Locale.isHebrewLocale() || UserDefaults.getMyUserDefaults().bool(forKey: "isZmanimInHebrew") }

    var body: some View {
        if #available(iOSApplicationExtension 16.0, *), family.isLockScreen {
            lockScreenBody
        } else {
            let isSmall = family == .systemSmall
            VStack(alignment: .leading, spacing: isSmall ? 3 : 5) {
                DayWidgetHeader(title: content.occasion, detail: isSmall ? "" : content.parasha)
                if isSmall && !content.parasha.isEmpty {
                    Text(content.parasha).font(.caption).foregroundColor(.secondary).oneLine()
                }
                if !isSmall { Divider() }
                ForEach(content.times, id: \.date) { time in
                    if isSmall {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(time.title).font(.system(size: 10)).foregroundColor(.secondary).oneLine()
                            Text("\(time.weekday) \(time.time)").font(.system(size: 14, weight: .semibold)).oneLine()
                        }
                    } else {
                        HStack {
                            Text(time.title).font(.system(size: 14)).oneLine()
                            Spacer(minLength: 8)
                            Text("\(time.weekday) \(time.time)").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .environment(\.layoutDirection, isHebrew ? .rightToLeft : .leftToRight)
        }
    }

    @available(iOSApplicationExtension 16.0, *)
    @ViewBuilder
    private var lockScreenBody: some View {
        if family == .accessoryInline {
            if let next = content.times.first {
                Text("\(next.title) \(next.weekday) \(next.time)")
            } else {
                Text(content.occasion)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(content.times, id: \.date) { time in
                    let isNext = time.date == content.times.first?.date
                    HStack {
                        Text(time.title).oneLine()
                        Spacer(minLength: 4)
                        Text(isNext ? "\(time.weekday) \(time.time)" : time.time).oneLine(0.8)
                    }
                    .font(isNext ? .headline : .body)
                    .widgetAccentable(isNext)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.layoutDirection, isHebrew ? .rightToLeft : .leftToRight)
        }
    }
}

struct ShabbatTimesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "shabbatTimes", provider: DayWidgetProvider<ShabbatTimesContent>()) { entry in
            ShabbatTimesWidgetView(content: entry.content)
                .widgetBackground(backgroundView: EmptyView())
                .widgetURL(WidgetPage.zmanim)
        }
        .supportedFamilies(familiesWithLockScreen([.systemSmall, .systemMedium], circular: false))
        .configurationDisplayName("Shabbat and Yom Tov".localized())
        .description("Candle lighting and the end of the next Shabbat or Yom Tov.".localized())
    }
}
