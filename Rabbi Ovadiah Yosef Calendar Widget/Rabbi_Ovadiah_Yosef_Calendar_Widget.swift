//
//  Rabbi_Ovadiah_Yosef_Calendar_Widget.swift
//  Rabbi Ovadiah Yosef Calendar Widget
//
//  Created by Elyahu Jacobi on 8/27/23.
//

import WidgetKit
import SwiftUI
import Intents
import KosherSwift
import ROYZmanimKit

struct Provider: IntentTimelineProvider {
    
    func placeholder(in context: Context) -> SimpleEntry {
        return SimpleEntry(
            dayOfWeek: "Sunday",
            hebrewDate: "1 Tishri, 5800".split(separator: " ").map { String($0) },
            parasha: "בראשית",
            upcomingZman: ZmanListEntry(title: "Sunset"),
            date: Date(),
            tachanun: "Tachanun",
            daf: "שבת ב",
            configuration: ConfigurationIntent(),
            isHebrew: isCurrentLanguageHebrew(lang: ConfigurationIntent().language),
            isAfterSunset: false,
            timezone: .current)
    }

    func getSnapshot(for configuration: ConfigurationIntent, in context: Context, completion: @escaping (SimpleEntry) -> ()) {
        
        let formatter = HebrewDateFormatter()
        formatter.hebrewFormat = true
        formatter.useGershGershayim = false

        getZmanimCalendarWithLocation(loadData: false) { zmanimCalendar in // a snapshot must be quick: the stored data
            let timezone = zmanimCalendar.geoLocation.timeZone
            let daf = formatter.formatDafYomiBavli(daf: getJewishCalendar(timezone: timezone).getDafYomiBavli()!)
            let upcomingZman = getNextUpcomingZman(forTime: Date(), zmanimCalendar: zmanimCalendar)
            let isAfterSunset = Date() > zmanimCalendar.getSunset() ?? Date()
            let jewishCalendar = getJewishCalendar(timezone: timezone)
            
            let entry = SimpleEntry(
                dayOfWeek: getDayOfWeek(language: configuration.language, timezone: timezone),
                hebrewDate: getHebrewDate(language: configuration.language, timezone: timezone, forTomorrow: isAfterSunset),
                parasha: getParshah(jewishCalendar: jewishCalendar),
                upcomingZman: upcomingZman,
                date: Date(),
                tachanun: jewishCalendar.getTachanun(),
                daf: daf,
                configuration: configuration,
                isHebrew: isCurrentLanguageHebrew(lang: configuration.language),
                isAfterSunset: isAfterSunset,
                timezone: timezone)

            completion(entry)
        }
    }

    func getTimeline(for configuration: ConfigurationIntent, in context: Context, completion: @escaping (Timeline<Entry>) -> ()) {
        let deadline = Date().addingTimeInterval(25)
        var entries: [SimpleEntry] = []
        
        let formatter = HebrewDateFormatter()
        formatter.hebrewFormat = true
        formatter.useGershGershayim = false

        getZmanimCalendarWithLocation() { zmanimCalendar in
            let timezone = zmanimCalendar.geoLocation.timeZone
            let daf = formatter.formatDafYomiBavli(daf: getJewishCalendar(timezone: timezone).getDafYomiBavli()!)
            let upcomingZman = getNextUpcomingZman(forTime: Date(), zmanimCalendar: zmanimCalendar)
            let isAfterSunset = Date() > zmanimCalendar.getSunset() ?? Date()
            
            let entry = SimpleEntry(
                dayOfWeek: getDayOfWeek(language: configuration.language, timezone: timezone),
                hebrewDate: getHebrewDate(language: configuration.language, timezone: timezone, forTomorrow: isAfterSunset),
                parasha: getParshah(jewishCalendar: getJewishCalendar(timezone: timezone)),
                upcomingZman: upcomingZman,
                date: Date(),
                tachanun: getJewishCalendar(timezone: timezone).getTachanun(),
                daf: daf,
                configuration: configuration,
                isHebrew: isCurrentLanguageHebrew(lang: configuration.language),
                isAfterSunset: isAfterSunset,
                timezone: timezone)
            
            entries.append(entry)
            
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timezone
            let nextMidnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())) ?? Date().addingTimeInterval(3600)
            // again at the next zman, midnight, or when newer weather data is due, whichever comes first
            let dataRefresh = ROYZmanim.timelineRefreshDate(geoLocation: zmanimCalendar.geoLocation)
            let timeline = Timeline(entries: entries, policy: .after(min(upcomingZman.zman ?? nextMidnight, nextMidnight, dataRefresh)))
            completeAfterNotificationsAreSet(by: deadline) {
                completion(timeline)
            }
        }
    }
}

struct SimpleEntry: TimelineEntry {
    let dayOfWeek: String
    let hebrewDate: [String]
    let parasha: String
    let upcomingZman: ZmanListEntry
    let date: Date
    let tachanun: String
    let daf: String
    let configuration: ConfigurationIntent
    let isHebrew: Bool
    let isAfterSunset: Bool
    let timezone: TimeZone
}

struct Rabbi_Ovadiah_Yosef_Calendar_WidgetEntryView : View {
    var entry: Provider.Entry
    
    @Environment(\.widgetFamily) var family
    
    @ViewBuilder
    var body: some View {
        if #available(iOSApplicationExtension 16.0, *), family.isLockScreen {
            lockScreenBody
        } else {
            homeScreenBody
        }
    }

    /// The lock screen: the Hebrew date (circular: day and month), and on the rectangular one the next zman and the parasha.
    @available(iOSApplicationExtension 16.0, *)
    @ViewBuilder
    var lockScreenBody: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Text(entry.hebrewDate[0])
                        .font(.system(size: 22, weight: .bold))
                        .underline(entry.isAfterSunset)
                        .widgetAccentable()
                    Text(entry.hebrewDate[1].replacingOccurrences(of: ",", with: ""))
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .padding(4)
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 0) {
                Text(entry.hebrewDate.joined(separator: " "))
                    .font(.headline)
                    .underline(entry.isAfterSunset)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .widgetAccentable()
                Text("\(entry.upcomingZman.title) \(nextZmanTime)")
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(entry.parasha)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default: // .accessoryInline
            Text(entry.hebrewDate.joined(separator: " "))
        }
    }

    private var nextZmanTime: String {
        (entry.upcomingZman.zman ?? entry.date).format(defaults: UserDefaults.getMyUserDefaults(), timezone: entry.timezone, secondTreatment: entry.upcomingZman.secondTreatment)
    }

    @ViewBuilder
    var homeScreenBody: some View {
        switch family {
        case .systemSmall:
            GeometryReader { geo in
                VStack(spacing: 0) {
                    Text(entry.dayOfWeek)
                        .font(.custom("Guttman Mantova", size: 26))
                        .bold()
                        .foregroundStyle(.red)
                    
                    HStack(spacing: 8) {
                        Text(entry.hebrewDate[0])// Day of month
                            .font(entry.isHebrew ? .custom("Guttman Mantova", size: 50) : .system(size: 50))
                            .bold()
                            .underline(entry.isAfterSunset)
                            .frame(alignment: .top)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        
                        VStack(alignment: .center, spacing: 0) {
                            Text(entry.hebrewDate[1].replacingOccurrences(of: ",", with: ""))// Month
                                .font(entry.isHebrew ? .custom("Guttman Mantova", size: geo.size.width  * 0.13) : .system(size: geo.size.width * 0.09))
                                .lineLimit(1)
                                .frame(alignment: .trailing)
                            Text(entry.hebrewDate[2])// Year
                                .font(entry.isHebrew ? .custom("Guttman Mantova", size: geo.size.width * 0.095) : .system(size: geo.size.width * 0.075))
                                .foregroundStyle(.gray)
                                .lineLimit(1)
                                .frame(alignment: .trailing)
                        }
                        .padding(.trailing, 10)
                    }
                    .padding(.horizontal)
                    .padding(.bottom)
                }
                .position(x: geo.size.width / 2, y: geo.size.height / 2) // Centers inside GeometryReader
            }
            .environment(\.layoutDirection, entry.isHebrew ? .rightToLeft : .leftToRight)
        case .systemMedium:
            HStack {
                VStack {
                    Text(entry.hebrewDate.joined(separator: " "))
                        .bold()
                        .underline(entry.isAfterSunset)
                        .multilineTextAlignment(.center)
                        .padding(.bottom, .leastNormalMagnitude)
                    Text(entry.parasha)
                        .font(.custom("Guttman Mantova", size: 18))
                }
                VStack {
                    Text(entry.upcomingZman.title)
                        .padding(.bottom, .leastNormalMagnitude)
                    Text((entry.upcomingZman.zman ?? entry.date).format(defaults: UserDefaults.getMyUserDefaults(), timezone: entry.timezone, secondTreatment: entry.upcomingZman.secondTreatment)).bold()
                }
                VStack {
                    Text(entry.tachanun
                        .replacingOccurrences(of: "There is Tachanun today", with: "Tachanun")
                        .replacingOccurrences(of: "There is only Tachanun in the morning", with: "Tachanun Morning Only"))
                        .padding(.bottom, .leastNormalMagnitude)
                    Text(entry.daf)
                }
            }
        default:
            VStack {
                Text(String(entry.isAfterSunset ? "🌙 " : "☀️ ").appending(entry.hebrewDate.joined(separator: " ")))
                    .bold()
                    .padding(.bottom, .leastNormalMagnitude)
                Text(entry.parasha)
            }
        }
    }
}

struct Rabbi_Ovadiah_Yosef_Calendar_Widget: Widget {
    let kind: String = "Rabbi_Ovadiah_Yosef_Calendar_Widget"

    var body: some WidgetConfiguration {
        IntentConfiguration(kind: kind, intent: ConfigurationIntent.self, provider: Provider()) { entry in
            Rabbi_Ovadiah_Yosef_Calendar_WidgetEntryView(entry: entry)
                .widgetBackground(backgroundView: EmptyView())
        }
        .configurationDisplayName("Rabbi Ovadiah Yosef Calendar Widget".localized())
        .description("This is a widget that will show relevant zmanim.".localized())
        .supportedFamilies(familiesWithLockScreen([.systemSmall, .systemMedium]))
        .contentMarginsDisabled()
    }
}

struct Rabbi_Ovadiah_Yosef_Calendar_Widget_Previews: PreviewProvider {
    static var previews: some View {
        let formatter = HebrewDateFormatter()
        formatter.hebrewFormat = true
        formatter.useGershGershayim = false
        let daf = formatter.formatDafYomiBavli(daf: JewishCalendar().getDafYomiBavli()!)

        var cal = ROYZmanimCalendar(geoLocation: GeoLocation())
        
        getZmanimCalendarWithLocation(loadData: false) { zmanimCalendar in
            cal = zmanimCalendar
        }
        
        let upcomingZman = getNextUpcomingZman(forTime: Date(), zmanimCalendar: cal)
        let isAfterSunset = Date() > cal.getSunset() ?? Date()
        
        let entry = SimpleEntry(
            dayOfWeek: getDayOfWeek(language: .systemDefault, timezone: cal.geoLocation.timeZone),
            hebrewDate: getHebrewDate(language: .systemDefault, timezone: cal.geoLocation.timeZone, forTomorrow: isAfterSunset),
            parasha: getParshah(jewishCalendar: getJewishCalendar(timezone: cal.geoLocation.timeZone)),
            upcomingZman: upcomingZman,
            date: upcomingZman.zman ?? Date(),
            tachanun: getJewishCalendar(timezone: cal.geoLocation.timeZone).getTachanun(),
            daf: daf,
            configuration: ConfigurationIntent(),
            isHebrew: isCurrentLanguageHebrew(lang: ConfigurationIntent().language),
            isAfterSunset: isAfterSunset,
            timezone: cal.geoLocation.timeZone)
        
        return Rabbi_Ovadiah_Yosef_Calendar_WidgetEntryView(entry: entry)
            .previewContext(WidgetPreviewContext(family: .systemMedium))
    }
}

func getDayOfWeek(language: LanguageSetting, timezone: TimeZone) -> String {
    let dateFormatter = DateFormatter()
    dateFormatter.dateFormat = "EEEE"
    dateFormatter.timeZone = timezone
    if language == .hebrew {
        dateFormatter.locale = .init(identifier: "he_IL")
    } else if language == .english {
        dateFormatter.locale = .init(identifier: "en_US")
    }
    
    return dateFormatter.string(from: Date())
}

func getHebrewDate(language: LanguageSetting, timezone: TimeZone = .current, forTomorrow: Bool = false) -> [String] {
    let formatter = HebrewDateFormatter().withCorrectEnglishMonths()

    switch language {
    case .hebrew:
        formatter.hebrewFormat = true
    case .english:
        formatter.hebrewFormat = false
    case .systemDefault:
        formatter.hebrewFormat = Locale.isHebrewLocale()
    case .unknown:
        formatter.hebrewFormat = Locale.isHebrewLocale()
    @unknown default:
        formatter.hebrewFormat = Locale.isHebrewLocale()
    }

    let jewishCalendar = forTomorrow ? getJewishCalendar(timezone: timezone).tomorrow() : getJewishCalendar(timezone: timezone)
    if formatter.hebrewFormat {
        return [formatter.formatHebrewNumber(number: jewishCalendar.getJewishDayOfMonth())
                    .replacingOccurrences(of: "׳", with: "")
                    .replacingOccurrences(of: "״", with: ""),
                formatter.formatMonth(jewishCalendar: jewishCalendar),
                formatter.formatHebrewNumber(number: jewishCalendar.getJewishYear())]
    }
    return [String(jewishCalendar.getJewishDayOfMonth()),
            formatter.formatMonth(jewishCalendar: jewishCalendar) + ",",
            String(jewishCalendar.getJewishYear())]
}

/// The calendar for the place the app is set to (ROYZmanim's weather-accurate calendar).
/// - loadData: first load the place's newer weather / terrain / haze data, waiting at most a few seconds (timelines);
///   false: only what the app stored (snapshots, previews).
public func getZmanimCalendarWithLocation(loadData: Bool = true, completion: @escaping (ROYZmanimCalendar) -> Void) {
    let defaults = UserDefaults.getMyUserDefaults()

    var locationName = ""
    var lat = 0.0
    var long = 0.0
    var elevation = 0.0
    var timezone = TimeZone.current
    
    func finish() {
        let hadNoName = locationName.isEmpty
        if hadNoName {
            locationName = "Lat: " + String(lat) + " Long: " + String(long)
        }
        if hadNoName && defaults.bool(forKey: "setElevationToLastKnownLocation") {
            elevation = defaults.double(forKey: "elevation" + (defaults.string(forKey: "lastKnownLocation") ?? ""))
        } else if defaults.bool(forKey: "useElevation") && defaults.object(forKey: "elevation" + locationName) != nil {//if we have been here before, use the elevation saved for this location
            elevation = defaults.double(forKey: "elevation" + locationName)
        } else {//we have never been here before, get the elevation from online
            elevation = 0//undo any previous values
        }
        let geoLocation = GeoLocation(locationName: locationName, latitude: lat, longitude: long, elevation: elevation, timeZone: timezone.corrected())
        if loadData {
            ROYZmanim.calendarAfterLoading(geoLocation: geoLocation, defaults: defaults, timeout: 12) { zmanimCalendar in
                completion(zmanimCalendar)
            }
        } else {
            completion(ROYZmanim.calendar(geoLocation: geoLocation, defaults: defaults))
        }
    }
    
    if defaults.bool(forKey: "useAdvanced") {
        locationName = defaults.string(forKey: "advancedLN") ?? ""
        lat = defaults.double(forKey: "advancedLat")
        long = defaults.double(forKey: "advancedLong")
        timezone = TimeZone(identifier: defaults.string(forKey: "advancedTimezone") ?? "") ?? TimeZone.current
    } else if defaults.bool(forKey: "useLocation1") {
        locationName = defaults.string(forKey: "location1") ?? ""
        lat = defaults.double(forKey: "location1Lat")
        long = defaults.double(forKey: "location1Long")
        timezone = TimeZone(identifier: defaults.string(forKey: "location1Timezone") ?? "") ?? TimeZone.current
    } else if defaults.bool(forKey: "useLocation2") {
        locationName = defaults.string(forKey: "location2") ?? ""
        lat = defaults.double(forKey: "location2Lat")
        long = defaults.double(forKey: "location2Long")
        timezone = TimeZone(identifier: defaults.string(forKey: "location2Timezone") ?? "") ?? TimeZone.current
    } else if defaults.bool(forKey: "useLocation3") {
        locationName = defaults.string(forKey: "location3") ?? ""
        lat = defaults.double(forKey: "location3Lat")
        long = defaults.double(forKey: "location3Long")
        timezone = TimeZone(identifier: defaults.string(forKey: "location3Timezone") ?? "") ?? TimeZone.current
    } else if defaults.bool(forKey: "useLocation4") {
        locationName = defaults.string(forKey: "location4") ?? ""
        lat = defaults.double(forKey: "location4Lat")
        long = defaults.double(forKey: "location4Long")
        timezone = TimeZone(identifier: defaults.string(forKey: "location4Timezone") ?? "") ?? TimeZone.current
    } else if defaults.bool(forKey: "useLocation5") {
        locationName = defaults.string(forKey: "location5") ?? ""
        lat = defaults.double(forKey: "location5Lat")
        long = defaults.double(forKey: "location5Long")
        timezone = TimeZone(identifier: defaults.string(forKey: "location5Timezone") ?? "") ?? TimeZone.current
    } else if defaults.bool(forKey: "useZipcode") {
        locationName = defaults.string(forKey: "locationName") ?? ""
        lat = defaults.double(forKey: "lat")
        long = defaults.double(forKey: "long")
        timezone = TimeZone(identifier: defaults.string(forKey: "timezone") ?? "") ?? TimeZone.current // may be missing or empty
    } else {
        let concurrentQueue = DispatchQueue(label: "widget", attributes: .concurrent)

        return LocationManager.shared.getUserLocation(timeout: 10) {
            location in concurrentQueue.async {
                if location != nil {
                    lat = location!.coordinate.latitude
                    long = location!.coordinate.longitude
                    timezone = TimeZone.current
                    LocationManager.shared.resolveLocationName(with: location!) { name in
                        locationName = name ?? ""
                        finish()
                    }
                } else {
                    if let saved = NotificationManager.lastDeviceLocation() {
                        lat = saved.latitude
                        long = saved.longitude
                        timezone = saved.timeZone
                        locationName = saved.name
                    }
                    finish()
                }
            }
        }
    }
    finish()
}

func getNextUpcomingZman(forTime: Date, zmanimCalendar: ROYZmanimCalendar) -> ZmanListEntry {
    let defaults = UserDefaults.getMyUserDefaults()
    var theZman: ZmanListEntry? = nil
    var zmanim = Array<ZmanListEntry>()
    var today = forTime
    let jewishCalendar = getJewishCalendar(timezone: zmanimCalendar.geoLocation.timeZone)
    
    today = today.advanced(by: -86400)//yesterday
    jewishCalendar.workingDate = today
    zmanimCalendar.workingDate = today
    zmanim = ZmanimFactory.addZmanim(list: zmanim, defaults: defaults, zmanimCalendar: zmanimCalendar, jewishCalendar: jewishCalendar)

    today = today.advanced(by: 86400)//today
    jewishCalendar.workingDate = today
    zmanimCalendar.workingDate = today
    zmanim = ZmanimFactory.addZmanim(list: zmanim, defaults: defaults, zmanimCalendar: zmanimCalendar, jewishCalendar: jewishCalendar)

    today = today.advanced(by: 86400)//tomorrow
    jewishCalendar.workingDate = today
    zmanimCalendar.workingDate = today
    zmanim = ZmanimFactory.addZmanim(list: zmanim, defaults: defaults, zmanimCalendar: zmanimCalendar, jewishCalendar: jewishCalendar)

    zmanimCalendar.workingDate = forTime//reset
    jewishCalendar.workingDate = forTime//reset
    
    for entry in zmanim {
        let zman = entry.zman
        if zman != nil {
            if zman! > Date() && (theZman == nil || zman! < theZman!.zman!) {
                theZman = entry
            }
        }
    }
    return theZman ?? ZmanListEntry(title: "Error", zman: Date())
}

func getJewishCalendar(timezone: TimeZone = .current) -> JewishCalendar {
    let jewishCalendar = JewishCalendar(workingDate: Date(), timezone: timezone)
    jewishCalendar.useModernHolidays = true
    
    let defaults = UserDefaults.getMyUserDefaults()

    jewishCalendar.inIsrael = defaults.bool(forKey: "inIsrael")
    
    return jewishCalendar
}

func getParshah(jewishCalendar: JewishCalendar) -> String {
    //forward jewish calendar to saturday
    while jewishCalendar.getDayOfWeek() != 7 {
        jewishCalendar.forward()
    }
    let hebrewDateFormatter = HebrewDateFormatter()
    hebrewDateFormatter.hebrewFormat = true
    //now that we are on saturday, check the parasha
    var parasha = hebrewDateFormatter.formatParshah(parsha: jewishCalendar.getParshah())
    let specialParasha = hebrewDateFormatter.formatSpecialParshah(jewishCalendar: jewishCalendar)
    
    if !specialParasha.isEmpty {
        parasha += " / " + specialParasha
    }
    if !parasha.isEmpty {
        return parasha
    } else {
        return "No Weekly Parasha".localized()
    }
}

func isCurrentLanguageHebrew(lang: LanguageSetting) -> Bool {
    switch lang {
    case .english:
        return false
    case .hebrew:
        return true
    case .systemDefault:
        return Locale.isHebrewLocale()
    case .unknown:
        return Locale.isHebrewLocale()
    }
}

/// Returns the timeline once the notifications are set (or at the deadline), so the widget's process isn't suspended while it is
/// in the middle of clearing and adding them. WidgetKit stops a timeline request after 30 seconds, so the deadline must come before that.
func completeAfterNotificationsAreSet(by deadline: Date, _ completion: @escaping () -> Void) {
    let lock = NSLock()
    var pending: (() -> Void)? = completion
    let finish = {
        lock.lock()
        let action = pending
        pending = nil
        lock.unlock()
        action?()
    }
    NotificationManager.instance.setNotificationsIfNotDoneToday(completion: finish)
    DispatchQueue.global().asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow), execute: finish)
}
