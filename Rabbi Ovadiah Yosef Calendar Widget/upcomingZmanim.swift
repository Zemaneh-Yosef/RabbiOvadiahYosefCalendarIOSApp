//
//  upcomingZmanim.swift
//  upcomingZmanim
//
//  Created by Elyahu Jacobi on 2/5/25.
//

import WidgetKit
import SwiftUI
import KosherSwift
import ROYZmanimKit

struct UpcomingZmanimProvider: IntentTimelineProvider {
    func placeholder(in context: Context) -> UpcomingZmanimEntry {
        return UpcomingZmanimEntry(
            date: Date(),
            zmanimInHebrew: false,
            timezone: .current,
            upcomingZmanim: [ZmanListEntry(title: "Mincha Gedolah".localized()),
                             ZmanListEntry(title: "Mincha Ketana".localized()),
                             ZmanListEntry(title: "Pelag HaMincha (Halacha Berura)".localized()),
                             ZmanListEntry(title: "Pelag HaMincha (Yalkut Yosef)".localized()),
                             ZmanListEntry(title: "Sunset".localized())])
    }

    func getSnapshot(for configuration: ConfigurationIntent, in context: Context, completion: @escaping (UpcomingZmanimEntry) -> ()) {
        getZmanimCalendarWithLocation(loadData: false) { zmanimCalendar in
            completion(UpcomingZmanimEntry(
                date: Date(),
                zmanimInHebrew: false,
                timezone: zmanimCalendar.geoLocation.timeZone,
                upcomingZmanim: [ZmanListEntry(title: "Mincha Gedolah".localized()),
                                 ZmanListEntry(title: "Mincha Ketana".localized()),
                                 ZmanListEntry(title: "Pelag HaMincha (Halacha Berura)".localized()),
                                 ZmanListEntry(title: "Pelag HaMincha (Yalkut Yosef)".localized()),
                                 ZmanListEntry(title: "Sunset".localized())]))
        }
    }

    func getTimeline(for configuration: ConfigurationIntent, in context: Context, completion: @escaping (Timeline<Entry>) -> ()) {
        let deadline = Date().addingTimeInterval(25)
        var entries: [UpcomingZmanimEntry] = []
        let defaults = UserDefaults.getMyUserDefaults()

        getZmanimCalendarWithLocation() { zmanimCalendar in
            let upcomingZmanim = getNextUpcomingZmanim(forTime: Date(), zmanimCalendar: zmanimCalendar)
            let entry = UpcomingZmanimEntry(
                date: Date(),
                zmanimInHebrew: defaults.bool(forKey: "isZmanimInHebrew"),
                timezone: zmanimCalendar.geoLocation.timeZone,
                upcomingZmanim: upcomingZmanim)
            
            entries.append(entry)
            
            // again at the next zman, or when newer weather data is due, whichever comes first
            let dataRefresh = ROYZmanim.timelineRefreshDate(geoLocation: zmanimCalendar.geoLocation)
            let timeline = Timeline(entries: entries, policy: .after(min(upcomingZmanim.first?.zman ?? Date().addingTimeInterval(3600), dataRefresh)))
            completeAfterNotificationsAreSet(by: deadline) {
                completion(timeline)
            }
        }
    }
}

struct UpcomingZmanimEntry: TimelineEntry {
    var date: Date
    var zmanimInHebrew: Bool
    var timezone: TimeZone
    let upcomingZmanim: [ZmanListEntry]
}

struct upcomingZmanimEntryView : View {
    var entry: UpcomingZmanimProvider.Entry
    @Environment(\.widgetFamily) var family
    func time(_ zmanEntry: ZmanListEntry) -> String {
        return (zmanEntry.zman ?? Date()).format(defaults: UserDefaults.getMyUserDefaults(), timezone: entry.timezone, secondTreatment: zmanEntry.secondTreatment)
    }
    
    @ViewBuilder
    var body: some View {
        if #available(iOSApplicationExtension 16.0, *), family.isLockScreen {
            lockScreenBody
        } else {
            homeScreenBody
        }
    }

    /// The lock screen: the next three zmanim (rectangular), or the next one (inline).
    @available(iOSApplicationExtension 16.0, *)
    @ViewBuilder
    var lockScreenBody: some View {
        if family == .accessoryInline {
            if let next = entry.upcomingZmanim.first {
                Text("\(next.title) \(time(next))")
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(0..<min(3, entry.upcomingZmanim.count), id: \.self) { index in
                    HStack {
                        Text(entry.upcomingZmanim[index].title)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        Spacer(minLength: 4)
                        Text(time(entry.upcomingZmanim[index]))
                            .lineLimit(1)
                    }
                    .font(index == 0 ? .headline : .body)
                    .widgetAccentable(index == 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    var homeScreenBody: some View {
        VStack(spacing: 4) { // Reduce spacing between rows
            ForEach(0..<min(family == .systemMedium ? 5 : 4, entry.upcomingZmanim.count), id: \.self) { index in
                HStack {
                    if entry.zmanimInHebrew && !Locale.isHebrewLocale() {
                        Text(time(entry.upcomingZmanim[index]))
                            .font(.system(size: 12))
                            .lineLimit(1)
                        Spacer()
                        Text(entry.upcomingZmanim[index].title.appending(index == 0 ? "➤" : ""))
                            .font(.system(size: 14))
                            .minimumScaleFactor(0.5)
                    } else {
                        Text(entry.upcomingZmanim[index].title.appending(index == 0 ? Locale.isHebrewLocale() ? "➤" : "◄" : ""))
                            .font(.system(size: 14))
                            .minimumScaleFactor(0.5)
                        Spacer()
                        Text(time(entry.upcomingZmanim[index]))
                            .font(.system(size: 12))
                            .lineLimit(1)
                    }
                }
                .overlay(Divider(), alignment: .bottom) // Add separator line
            }
        }
    }
}

struct UpcomingZmanim: Widget {
    let kind: String = "upcomingZmanim"

    var body: some WidgetConfiguration {
        IntentConfiguration(kind: kind, intent: ConfigurationIntent.self, provider: UpcomingZmanimProvider()) { entry in
            upcomingZmanimEntryView(entry: entry)
                .widgetBackground(backgroundView: EmptyView())
        }
        .supportedFamilies(familiesWithLockScreen([.systemSmall, .systemMedium], circular: false))
        .configurationDisplayName("Upcoming Zmanim Widget".localized())
        .description("Show the four/five next upcoming zmanim.".localized())
    }
}

func getNextUpcomingZmanim(forTime: Date, zmanimCalendar: ROYZmanimCalendar, count: Int = 5) -> [ZmanListEntry] {
    let defaults = UserDefaults.getMyUserDefaults()
    var upcomingZmanim: [ZmanListEntry] = []
    var zmanim = Array<ZmanListEntry>()
    var today = forTime
    let jewishCalendar = getJewishCalendar(timezone: zmanimCalendar.geoLocation.timeZone)
    
    // Load yesterday's zmanim
    today = today.advanced(by: -86400)
    jewishCalendar.workingDate = today
    zmanimCalendar.workingDate = today
    zmanim = ZmanimFactory.addZmanim(list: zmanim, defaults: defaults, zmanimCalendar: zmanimCalendar, jewishCalendar: jewishCalendar)

    // Load today's zmanim
    today = today.advanced(by: 86400)
    jewishCalendar.workingDate = today
    zmanimCalendar.workingDate = today
    zmanim = ZmanimFactory.addZmanim(list: zmanim, defaults: defaults, zmanimCalendar: zmanimCalendar, jewishCalendar: jewishCalendar)

    // Load tomorrow's zmanim
    today = today.advanced(by: 86400)
    jewishCalendar.workingDate = today
    zmanimCalendar.workingDate = today
    zmanim = ZmanimFactory.addZmanim(list: zmanim, defaults: defaults, zmanimCalendar: zmanimCalendar, jewishCalendar: jewishCalendar)

    // Reset to the original date
    zmanimCalendar.workingDate = forTime
    jewishCalendar.workingDate = forTime
    
    // Filter upcoming zmanim (sorted by time)
    let filteredZmanim: [ZmanListEntry] = zmanim
        .filter { $0.zman != nil && $0.zman! > Date() }
        .sorted { $0.zman! < $1.zman! }
    
    // Take the next `count` zmanim (five by default)
    upcomingZmanim = Array(filteredZmanim.prefix(count))
    
    // Ensure at least one entry is returned, even if there's an error
    if upcomingZmanim.isEmpty {
        return [ZmanListEntry(title: "Error", zman: Date())]
    }
    
    return upcomingZmanim
}

// MARK: - Detailed zmanim widget (port of Android's ZmanimDetailedWidget)
// Top row: Gregorian date | location | Hebrew date. Under it the parasha with Tachanun and Daf Yomi beside it,
// then as many of the upcoming zmanim (same list as the Upcoming Zmanim widget) as fit the widget's height.

struct DetailedZmanimProvider: IntentTimelineProvider {
    func placeholder(in context: Context) -> DetailedZmanimEntry {
        return DetailedZmanimEntry.sample
    }

    func getSnapshot(for configuration: ConfigurationIntent, in context: Context, completion: @escaping (DetailedZmanimEntry) -> ()) {
        getZmanimCalendarWithLocation() { zmanimCalendar in
            completion(makeDetailedZmanimEntry(configuration: configuration, zmanimCalendar: zmanimCalendar))
        }
    }

    func getTimeline(for configuration: ConfigurationIntent, in context: Context, completion: @escaping (Timeline<Entry>) -> ()) {
        let deadline = Date().addingTimeInterval(25)

        getZmanimCalendarWithLocation() { zmanimCalendar in
            let entry = makeDetailedZmanimEntry(configuration: configuration, zmanimCalendar: zmanimCalendar)

            // Refresh when the next zman passes (sunset is one of them, so the Hebrew date rolls over), or at midnight for the Gregorian date
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = entry.timezone
            let nextMidnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())) ?? Date().addingTimeInterval(3600)
            var refreshDate = nextMidnight
            if let nextZman = entry.upcomingZmanim.first?.zman, nextZman > Date(), nextZman < nextMidnight {
                refreshDate = nextZman
            }

            let timeline = Timeline(entries: [entry], policy: .after(refreshDate))
            completeAfterNotificationsAreSet(by: deadline) {
                completion(timeline)
            }
        }
    }
}

struct DetailedZmanimEntry: TimelineEntry {
    let date: Date
    let gregorianDate: String
    let locationName: String
    let hebrewDate: String
    let isAfterSunset: Bool
    let parasha: String
    let tachanun: String
    let daf: String
    let zmanimInHebrew: Bool
    let timezone: TimeZone
    let upcomingZmanim: [ZmanListEntry]
}

extension DetailedZmanimEntry {
    /// More than a large widget can show; the view shows as many of these as fit.
    static let maxZmanim = 15

    static var sample: DetailedZmanimEntry {
        return DetailedZmanimEntry(
            date: Date(),
            gregorianDate: "1 January",
            locationName: "Jerusalem",
            hebrewDate: "1 Tevet",
            isAfterSunset: false,
            parasha: "בראשית",
            tachanun: "Tachanun Today",
            daf: "שבת ב",
            zmanimInHebrew: false,
            timezone: .current,
            upcomingZmanim: [ZmanListEntry(title: "Mincha Gedolah".localized()),
                             ZmanListEntry(title: "Mincha Ketana".localized()),
                             ZmanListEntry(title: "Pelag HaMincha (Halacha Berura)".localized()),
                             ZmanListEntry(title: "Pelag HaMincha (Yalkut Yosef)".localized()),
                             ZmanListEntry(title: "Sunset".localized())])
    }
}

func makeDetailedZmanimEntry(configuration: ConfigurationIntent, zmanimCalendar: ROYZmanimCalendar) -> DetailedZmanimEntry {
    let defaults = UserDefaults.getMyUserDefaults()
    let timezone = zmanimCalendar.geoLocation.timeZone
    let now = Date()
    let isAfterSunset = now > zmanimCalendar.getSunset() ?? now

    // Gregorian date, in the language chosen for the widget (like getDayOfWeek)
    let gregorianFormatter = DateFormatter()
    gregorianFormatter.timeZone = timezone
    if configuration.language == .hebrew {
        gregorianFormatter.locale = Locale(identifier: "he_IL")
    } else if configuration.language == .english {
        gregorianFormatter.locale = Locale(identifier: "en_US")
    }
    gregorianFormatter.setLocalizedDateFormatFromTemplate("dMMMM")

    // Hebrew date without the year, rolled over after sunset like the main widget
    let hebrewDate = getHebrewDate(language: configuration.language, timezone: timezone, forTomorrow: isAfterSunset)
        .prefix(2)
        .joined(separator: " ")
        .replacingOccurrences(of: ",", with: "")

    let locationName: String? = zmanimCalendar.geoLocation.locationName

    let tachanun = getJewishCalendar(timezone: timezone).getTachanun()
        .replacingOccurrences(of: "No Tachanun today", with: "No Tachanun")
        .replacingOccurrences(of: "There is Tachanun today", with: "Tachanun Today")
        .replacingOccurrences(of: "Tachanun only in the morning", with: "Tachanun AM only")

    let dafFormatter = HebrewDateFormatter()
    dafFormatter.hebrewFormat = true
    dafFormatter.useGershGershayim = false
    var daf = ""
    if let dafYomi = getJewishCalendar(timezone: timezone).getDafYomiBavli() {
        daf = dafFormatter.formatDafYomiBavli(daf: dafYomi)
    }

    // Same zmanim list as the Upcoming Zmanim widget, with the opinion names abbreviated to save width
    let zmanimNames = ZmanimTimeNames(defaults: defaults)
    let upcomingZmanim = getNextUpcomingZmanim(forTime: now, zmanimCalendar: zmanimCalendar, count: DetailedZmanimEntry.maxZmanim).map { zman -> ZmanListEntry in
        var shortened = zman
        shortened.title = zman.title
            .replacingOccurrences(of: zmanimNames.getHalachaBerurahString(), with: zmanimNames.getAbbreviatedHalachaBerurahString())
            .replacingOccurrences(of: zmanimNames.getYalkutYosefString(), with: zmanimNames.getAbbreviatedYalkutYosefString())
        return shortened
    }

    return DetailedZmanimEntry(
        date: now,
        gregorianDate: gregorianFormatter.string(from: now),
        locationName: locationName ?? "",
        hebrewDate: hebrewDate,
        isAfterSunset: isAfterSunset,
        parasha: getParshah(jewishCalendar: getJewishCalendar(timezone: timezone)),
        tachanun: tachanun,
        daf: daf,
        zmanimInHebrew: defaults.bool(forKey: "isZmanimInHebrew"),
        timezone: timezone,
        upcomingZmanim: upcomingZmanim)
}

struct DetailedZmanimEntryView: View {
    var entry: DetailedZmanimProvider.Entry
    @Environment(\.widgetFamily) var family
    /// Height of one zman row. Scales with Dynamic Type, so the number of rows that fit does too.
    @ScaledMetric(relativeTo: .subheadline) var rowHeight: CGFloat = 22

    @ViewBuilder
    var body: some View {
        if #available(iOSApplicationExtension 17.0, *) {
            content // iOS 17+ adds the standard widget content margins
        } else {
            content.padding()
        }
    }

    private var content: some View {
        VStack(spacing: 6) {
            header
            Divider()
            dayInfo
            zmanimList
        }
    }

    /// Gregorian date | location | Hebrew date, kept in this order in every language (as on Android)
    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(entry.gregorianDate)
                .font(Font.footnote.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(entry.locationName)
                .font(Font.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
            Text(entry.hebrewDate)
                .font(Font.footnote.weight(.semibold))
                .underline(entry.isAfterSunset)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .environment(\.layoutDirection, .leftToRight)
    }

    /// Tachanun over Daf Yomi, to the left of the parasha, centered as one group
    private var dayInfo: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.tachanun)
                    .font(Font.caption)
                if !entry.daf.isEmpty {
                    Text(entry.daf)
                        .font(Font.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            Text(entry.parasha)
                .font(family == .systemMedium ? Font.title2.bold() : Font.title.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .layoutPriority(1)
        }
        .frame(maxWidth: .infinity)
        .environment(\.layoutDirection, .leftToRight)
    }

    /// As many upcoming zmanim as fit in the space left: the available height divided by the (Dynamic Type scaled) row height
    private var zmanimList: some View {
        GeometryReader { geo in
            let rows = min(entry.upcomingZmanim.count, max(0, Int(geo.size.height / rowHeight)))
            VStack(spacing: 0) {
                ForEach(0..<rows, id: \.self) { index in
                    zmanRow(entry.upcomingZmanim[index], isNext: index == 0)
                        .frame(height: rowHeight)
                        .overlay(index < rows - 1 ? Divider() : nil, alignment: .bottom)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func zmanRow(_ zman: ZmanListEntry, isNext: Bool) -> some View {
        let weight: Font.Weight = isNext ? .semibold : .regular
        let title = Text(zman.title)
            .font(Font.subheadline.weight(weight))
        let time = Text((zman.zman ?? entry.date).format(defaults: UserDefaults.getMyUserDefaults(), timezone: entry.timezone, secondTreatment: zman.secondTreatment))
            .font(Font.subheadline.monospacedDigit().weight(weight))
        return HStack(spacing: 8) {
            // Like the Upcoming Zmanim widget: Hebrew zman names go on the right when the phone isn't in Hebrew
            if entry.zmanimInHebrew && !Locale.isHebrewLocale() {
                time
                Spacer(minLength: 4)
                title
            } else {
                title
                Spacer(minLength: 4)
                time
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
}

struct DetailedZmanim: Widget {
    let kind: String = "detailedZmanim"

    var body: some WidgetConfiguration {
        IntentConfiguration(kind: kind, intent: ConfigurationIntent.self, provider: DetailedZmanimProvider()) { entry in
            DetailedZmanimEntryView(entry: entry)
                .widgetBackground(backgroundView: EmptyView())
        }
        .supportedFamilies([.systemMedium, .systemLarge, .systemExtraLarge])
        .configurationDisplayName("Detailed Zmanim Widget".localized())
        .description("Shows the date, parasha, Tachanun, Daf Yomi and the next upcoming zmanim.".localized())
    }
}
