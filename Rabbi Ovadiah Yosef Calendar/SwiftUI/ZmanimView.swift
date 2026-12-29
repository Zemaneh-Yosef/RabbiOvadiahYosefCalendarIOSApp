//
//  ZmanimView.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by Elyahu Jacobi on 2/10/25.
//

import SwiftUI
import KosherSwift
import ROYZmanimKit
import WatchConnectivity
import WidgetKit
import SunCalc
import CoreLocation
import ActivityKit
import Combine
import SwiftyJSON

struct ZmanimView: View {
    @State var locationName: String = ""
    @State var lat: Double = 0
    @State var long: Double = 0
    @State var elevation: Double = 0.0
    @State var timezone: TimeZone = TimeZone.current
    @State var shabbatMode: Bool = false
    @State var useElevation: Bool = false
    @State var userChosenDate: Date = Date()
    @State var nextUpcomingZman: Date? = nil
    @State private var zmanimCalendar = ROYZmanimCalendar(geoLocation: GeoLocation())
    @State var jewishCalendar: JewishCalendar = JewishCalendar()
    let defaults = UserDefaults.getMyUserDefaults()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var zmanimList: [ZmanListEntry] = []
    @State private var autoScroller = ShabbatAutoScroller()
    @State var timerForShabbatMode: Publishers.Autoconnect<Timer.TimerPublisher> = .init(upstream: .init(interval: .greatestFiniteMagnitude, runLoop: .current, mode: .default))
    @State var timerForNextZman: Timer?
    var shouldAddMisheyakirZman = false
    @StateObject private var sessionManager = WCSessionManager.shared
    @State var useSimpleList = false
    @State var useWeeklyView = false
    @State var showSetup = false
    @State var didLocationUpdate = false // DO NOT DELETE
    @State var forceUpdate = 1
    /// The place the list was last built for: only another place rebuilds it from scratch (see `rebuildListIfPlaceChanged`).
    @State private var listPlace: ListPlace?
    /// The phone could not be found: show the list as it is instead of shimmering on.
    @State private var locationFailed = false
    @State var datePickerIsVisible = false
    @State var hebrewDatePickerIsVisible = false
    @State var contentHeight: CGFloat = 0 // for weekly view
    @State var scrollToTop = false
    
    @State var showLocationServicesDisabledAlert = false
    @State var showInIsraelAlert = false
    @State var showOutOfIsraelAlert = false
    @State var showAppUpdateAlert = false
    @State var appStoreURL: String? = nil
    @State var showShareSheet = false
    @State var nextView = NextView.none
    @State var showNextView = false
    @State var isBannerHidden = false
    @State var isFirstTimeForShabbatBanner = true
    @State private var zmanInfoRequest: ZmanInfoRequest? = nil
    /// The walkthrough of the list after the first setup (see ZmanimShowcase).
    @State private var showcaseStep = ZmanimShowcase.Step.none
    @State private var pendingZmanInfoAction: ZmanEntryInfoView.Action? = nil
    /// The weather / terrain / haze data (ROYZmanim): what the list header says while it loads, and whether with a spinner.
    @State private var dataStatus: String? = nil
    @State private var dataStatusIsLoading = false
    /// The place whose status pill the user closed: it stays closed for that place (Android's mRefractionDismissedPlace).
    @State private var dataStatusDismissedPlace: String?
    /// The shown day's visible sunrise is being computed with newly loaded data.
    @State private var calculatingVisibleSunrise = false
    /// The load running now (place and settings), so the same load isn't started twice.
    @State private var dataLoadKey: String? = nil
    /// The data the list, the widgets, the notifications and the watch were last refreshed for.
    @State private var lastLoadedContext: ObjectIdentifier? = nil
    /// The last failed load the user was told about (epoch ms), so each failure is told once.
    @State private var lastFailureShown: Double? = nil
    let hebrewDays = ["ראשון", "שני", "שלישי", "רביעי", "חמישי", "שישי", "שבת"]
    let englishDaysFull = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    let englishDays = ["Sun", "Mon", "Tues", "Wed", "Thu", "Fri", "Sat"]
    
    func startShabbatMode() {
        userChosenDate = Date()
        GlobalStruct.userChosenDate = userChosenDate
        syncCalendarDates()
        updateZmanimList()
        isBannerHidden = false
        scheduleTimer()//to update zmanim at 12AM
        autoScroller.start()
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func endShabbatMode() {
        autoScroller.stop()
        timerForShabbatMode = .init(upstream: .init(interval: .greatestFiniteMagnitude, runLoop: .current, mode: .default))
        UIApplication.shared.isIdleTimerDisabled = defaults.bool(forKey: "keepMainScreenOn")
        updateZmanimList()
    }
    
    func scheduleTimer() {
        let calendar = locationCalendar // midnight where the location is
        let currentDate = Date()
        var dateComponents = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: currentDate)
        dateComponents.day! += 1
        dateComponents.hour = 0
        dateComponents.minute = 0
        dateComponents.second = 2
        let targetDate = calendar.date(from: dateComponents)!

        let timeInterval = calendar.dateComponents([.second], from: currentDate, to: targetDate).second!
        timerForShabbatMode = Timer.publish(every: TimeInterval(timeInterval), on: .main, in: .common).autoconnect()
    }
    
    func formatDate(using calendar: Calendar = Calendar.current, format: String) -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = format
        dateFormatter.locale = Locale.current
        dateFormatter.calendar = calendar
        return dateFormatter.string(from: GlobalStruct.userChosenDate)
    }
    
//    func getFastStartTime() -> String {
//        let zmanimNames = ZmanimTimeNames(defaults: defaults)
//        let useAHZmanim = defaults.bool(forKey: "LuachAmudeiHoraah")
//        if jewishCalendar.isTaanis()
//            && !jewishCalendar.isTishaBav()
//            && !jewishCalendar.isYomKippur() {
//            return zmanimNames.getTaanitString() +
//            zmanimNames.getStartsString() + ": " +
//            ((useAHZmanim ? zmanimCalendar.getAlosAmudeiHoraah() : zmanimCalendar.getAlos72Zmanis() ?? Date())?.format(defaults: defaults, timezone: timezone, secondTreatment: .roundEarlier) ?? "")
//        } else if jewishCalendar.tomorrow().isTaanis() && jewishCalendar.tomorrow().isTishaBav() {
//            return zmanimNames.getTaanitString() +
//            zmanimNames.getStartsString() + ": " +
//            (zmanimCalendar.getSunsetBasedOnElevationSetting()?.format(defaults: defaults, timezone: timezone, secondTreatment: .roundEarlier) ?? "")
//        } else {
//            if jewishCalendar.tomorrow().isTaanis() && !jewishCalendar.tomorrow().isTishaBav() {
//                zmanimCalendar.workingDate = zmanimCalendar.workingDate.addingTimeInterval(86400)
//                let tomorrowAlot = (useAHZmanim ? zmanimCalendar.getAlosAmudeiHoraah() : zmanimCalendar.getAlos72Zmanis())?.format(defaults: defaults, timezone: timezone, secondTreatment: .roundEarlier) ?? ""
//                zmanimCalendar.workingDate = zmanimCalendar.workingDate.addingTimeInterval(-86400)
//                return zmanimNames.getTaanitString() + zmanimNames.getStartsString() + ": " + tomorrowAlot
//            } else {
//                zmanimCalendar.workingDate = zmanimCalendar.workingDate.addingTimeInterval(-86400)
//                let yesterdaySunset = zmanimCalendar.getSunsetBasedOnElevationSetting()?.format(defaults: defaults, timezone: timezone, secondTreatment: .roundEarlier) ?? ""
//                zmanimCalendar.workingDate = zmanimCalendar.workingDate.addingTimeInterval(86400)
//                return zmanimNames.getTaanitString() + zmanimNames.getStartsString() + ": " + yesterdaySunset
//            }
//        }
//    }
//    
//    func getFastEndTime() -> String {
//        let zmanimNames = ZmanimTimeNames(defaults: defaults)
//        let useAHZmanim = defaults.bool(forKey: "LuachAmudeiHoraah")
//        if jewishCalendar.isTaanis()
//            && jewishCalendar.getYomTovIndex() != JewishCalendar.YOM_KIPPUR {
//            return zmanimNames.getTzaitString() + zmanimNames.getTaanitString() + zmanimNames.getEndsString() + ": " + ((useAHZmanim ? zmanimCalendar.getTzaisAmudeiHoraahLChumra() : zmanimCalendar.getTzaisAteretTorah(minutes: 20))?.format(defaults: defaults, timezone: timezone, secondTreatment: .roundLater) ?? "")
//        } else {// This method was called the day before
//            zmanimCalendar.workingDate = zmanimCalendar.workingDate.addingTimeInterval(86400)
//            let fastEnds = (useAHZmanim ? zmanimCalendar.getTzaisAmudeiHoraahLChumra() ?? Date() : zmanimCalendar.getTzaisAteretTorah(minutes: 20) ?? Date()).format(defaults: defaults, timezone: timezone, secondTreatment: .roundLater)
//            zmanimCalendar.workingDate = zmanimCalendar.workingDate.addingTimeInterval(-86400)
//            return zmanimNames.getTaanitString() + zmanimNames.getEndsString() + ": " + fastEnds
//        }
//    }
//    
//    func getShabbatStartEndsAsString() -> String {
//        let zmanimNames = ZmanimTimeNames(defaults: defaults)
//        let useAHZmanim = defaults.bool(forKey: "LuachAmudeiHoraah")
//        let backup = jewishCalendar.workingDate
//        while jewishCalendar.isAssurBemelacha() {
//            jewishCalendar.back()// go back until the start of shabbat/yom tov
//        }
//        zmanimCalendar.workingDate = jewishCalendar.workingDate
//        let startTime = zmanimCalendar.getCandleLighting()?.format(defaults: defaults, timezone: timezone, secondTreatment: .roundEarlier) ?? ""
//        while jewishCalendar.tomorrow().isAssurBemelacha() {
//            jewishCalendar.forward()
//        }
//        zmanimCalendar.workingDate = jewishCalendar.workingDate
//        zmanimCalendar.ateretTorahSunsetOffset = defaults.bool(forKey: "inIsrael") ? 30 : 40
//        if defaults.object(forKey: "shabbatOffset") != nil {
//            zmanimCalendar.ateretTorahSunsetOffset = Double(defaults.integer(forKey: "shabbatOffset"))
//        }
//        var endShabbat: Date?
//        if !defaults.bool(forKey: "overrideAHEndShabbatTime") {// default zman
//            endShabbat = (useAHZmanim ? zmanimCalendar.getTzaisShabbosAmudeiHoraah() : zmanimCalendar.getTzaisAteretTorah())
//        } else {// if user wants to override
//            if defaults.integer(forKey: "endOfShabbatOpinion") == 1 || defaults.object(forKey: "endOfShabbatOpinion") == nil {
//                endShabbat = zmanimCalendar.getTzaisAteretTorah()
//            } else if defaults.integer(forKey: "endOfShabbatOpinion") == 2 {
//                endShabbat = zmanimCalendar.getTzaisShabbosAmudeiHoraah()
//            } else {
//                endShabbat = zmanimCalendar.getTzaisShabbosAmudeiHoraahLesserThan40()
//            }
//        }
//        let endTime = endShabbat?.format(defaults: defaults, timezone: timezone, secondTreatment: .roundLater) ?? ""
//        let result = getShabbatAndOrChag()
//            .appending(zmanimNames.getStartsString())
//            .appending(": ")
//            .appending(startTime)
//            .appending(" - ")
//            .appending(zmanimNames.getEndsString())
//            .appending(": ")
//            .appending(endTime)
//        jewishCalendar.workingDate = backup
//        return result
//    }
    
    func getShabbatAndOrChag() -> String {
        let hebrew = defaults.bool(forKey: "isZmanimInHebrew")
        
        if jewishCalendar.isYomTovAssurBemelacha() && jewishCalendar.getDayOfWeek() == 7 {
            return hebrew ? "שבת/חג" : "Shabbat/Ḥag";
        } else if jewishCalendar.getDayOfWeek() == 7 {
            return hebrew ? "שבת" : "Shabbat";
        } else {
            let americanized = defaults.bool(forKey: "isZmanimAmericanized")
            return hebrew ? "חג" :
            americanized ? "Chag" : "Ḥag";
        }
    }
    
    func getMoonRiseSet(isRise: Bool) -> String {
        do {
            var cal = Calendar.current
            cal.timeZone = timezone
            let moonTimes = try MoonTimes.compute()
                .on(cal.startOfDay(for: userChosenDate))
                .at(lat, long)
                .timezone(timezone)
                .limit(TimeInterval.ofDays(1))
                .execute()
            if (moonTimes.alwaysUp) {
                return "The moon is up all night".localized()
            } else if (moonTimes.alwaysDown) {
                return "There is no moon tonight".localized()
            } else {
                let dateFormatterForMoonTimes = DateFormatter()
                dateFormatterForMoonTimes.dateFormat = Locale.isHebrewLocale() ? "H:mm" : "h:mm aa"
                dateFormatterForMoonTimes.timeZone = timezone
                var moonRiseSet = ""
                if (isRise && moonTimes.rise != nil) {
                    moonRiseSet += "Moonrise: ".localized() + dateFormatterForMoonTimes.string(from: Date(timeIntervalSince1970: moonTimes.rise!.timeIntervalSince1970))
                }
                if (!isRise && moonTimes.set != nil) {
                    moonRiseSet += "Moonset: ".localized() + dateFormatterForMoonTimes.string(from: Date(timeIntervalSince1970: moonTimes.set!.timeIntervalSince1970))
                }
                if (!moonRiseSet.isEmpty) {
                    return moonRiseSet
                }
            }
        } catch {
            print(error)
        }
        return ""
    }
    
    func updateZmanimList(add66Misheyakir: Bool = false) {
        // the walkthrough's second step points at both Talit/Tefilin rows: a rebuild while it shows (the weather update
        // finishing) keeps the 66 row the user opened
        let add66Misheyakir = add66Misheyakir
            || (showcaseStep != .none && zmanimList.contains(where: { $0.type == .misheyakir66Zman }))
        zmanimList = []
        if !useSimpleList {
            zmanimList = ZmanimFactory.addZmanim(list: zmanimList, defaults: defaults, zmanimCalendar: zmanimCalendar.copy(), jewishCalendar: jewishCalendar.copy(), add66Misheyakir: add66Misheyakir)
            return
        }
        if defaults.bool(forKey: "showShabbatMevarchim") {
            if (jewishCalendar.isShabbosMevorchim()) {
                zmanimList.append(ZmanListEntry(title: "שבת מברכים"))
            }
        }
        let hebrewDateFormatter = HebrewDateFormatter()
        hebrewDateFormatter.hebrewFormat = false
        let specialDay = jewishCalendar.getSpecialDay(addOmer:false)
        if !specialDay.isEmpty {
            zmanimList.append(ZmanListEntry(title:specialDay, type: .specialDay))
        }
        if jewishCalendar.isEruvTavshilimMadeToday() {
            zmanimList.append(ZmanListEntry(title: "Eruv Tavshilin".localized(), type: .eruvTavshilin))
        }
        let omerDay = jewishCalendar.addDayOfOmer(result: Array())
        if omerDay.count == 1 && !omerDay[0].isEmpty {
            zmanimList.append(ZmanListEntry(title:omerDay[0], type: .dayOfOmer))
        }
        if jewishCalendar.is3Weeks() {
            if jewishCalendar.is9Days() {
                if jewishCalendar.isShevuahShechalBo() {
                    zmanimList.append(ZmanListEntry(title: "Shevuah Shechal Bo".localized(), type: .shevuaShechalBo))
                } else {
                    zmanimList.append(ZmanListEntry(title: "Nine Days".localized(), type: .nineDays))
                }
            } else {
                zmanimList.append(ZmanListEntry(title: "Three Weeks".localized(), type: .threeWeeks))
            }
        }
        if jewishCalendar.isRoshHashana() && jewishCalendar.isShmitaYear() {
            zmanimList.append(ZmanListEntry(title: "This year is a Shemita year".localized(), type: .shmitaYear))
        }
        let music = jewishCalendar.isOKToListenToMusic()
        if !music.isEmpty {
            zmanimList.append(ZmanListEntry(title: music, type: .music))
        }
        let hallel = jewishCalendar.getHallelOrChatziHallel()
        if !hallel.isEmpty {
            zmanimList.append(ZmanListEntry(title: hallel, type: .hallelOrChatziHallel))
        }
        let ulChaparatPesha = jewishCalendar.getIsUlChaparatPeshaSaid()
        if !ulChaparatPesha.isEmpty {
            zmanimList.append(ZmanListEntry(title: ulChaparatPesha, type: .ulchaparatPesha))
        }
        zmanimList.append(ZmanListEntry(title:jewishCalendar.getTachanun(), type: .tachanun))
        if (jewishCalendar.isPurimMeshulash()) {
            zmanimList.append(ZmanListEntry(title: "No Tachanun in Yerushalayim or a Safek Mukaf Choma".localized(), type: .purimMeshulash))
        }
        let bircatHelevana = jewishCalendar.getBirchatLevanaStatus()
        if !bircatHelevana.isEmpty {
            zmanimList.append(ZmanListEntry(title: bircatHelevana, type: .birchatHalevana))
            if let nightfall = zmanimCalendar.getTzeitHacochavim(defaults: defaults),
               let dawn = getAlotHashacharDateForTomorrow() {
                let summary = getMoonSummary(start: nightfall, dawn: dawn)
                if !summary.isEmpty {
                    zmanimList.append(ZmanListEntry(title: summary, type: .moonStatus))
                }
            }
        }
        if jewishCalendar.isBirkasHachamah() {
            zmanimList.append(ZmanListEntry(title: "Birkat Ha'Ḥamah is said today".localized(), type: .birkatHachamah))
        }
        
        if (jewishCalendar.tomorrow().getDayOfWeek() == 7
            && jewishCalendar.tomorrow().getYomTovIndex() == JewishCalendar.EREV_PESACH) {
            zmanimList.append(ZmanListEntry(title: "Burn your Ḥametz today".localized(), type: .burnChametz))
        }
        
        let dateFormatter = DateFormatter()
        if Locale.isHebrewLocale() {
            dateFormatter.dateFormat = "H:mm"
        } else {
            dateFormatter.dateFormat = "h:mm aa"
        }
        dateFormatter.timeZone = timezone
        let tekufaSetting = defaults.integer(forKey: "tekufaOpinion")
        if (tekufaSetting == 0 && !defaults.bool(forKey: "LuachAmudeiHoraah")) || tekufaSetting == 1 { // 0 is default
            let tekufa = jewishCalendar.getTekufaAsDate()
            if tekufa != nil {
                if locationCalendar.isDate(tekufa!, inSameDayAs: userChosenDate) {
                    zmanimList.append(ZmanListEntry(title: "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: tekufa!), type: .tekufaTime))
                    addTekufaLength(tekufa, dateFormatter)
                }
            }
            jewishCalendar.forward()
            let checkTomorrowForTekufa = jewishCalendar.getTekufaAsDate()
            if checkTomorrowForTekufa != nil {
                if locationCalendar.isDate(checkTomorrowForTekufa!, inSameDayAs: userChosenDate) {
                    zmanimList.append(ZmanListEntry(title: "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: checkTomorrowForTekufa!), type: .tekufaTime))
                    addTekufaLength(checkTomorrowForTekufa, dateFormatter)
                }
            }
        } else if tekufaSetting == 2 || (tekufaSetting == 0 && defaults.bool(forKey: "LuachAmudeiHoraah")) {
            let tekufa = jewishCalendar.getTekufaAsDate(shouldMinus21Minutes: true)
            if tekufa != nil {
                if locationCalendar.isDate(tekufa!, inSameDayAs: userChosenDate) {
                    zmanimList.append(ZmanListEntry(title: "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized().localized() + " is today at ".localized() + dateFormatter.string(from: tekufa!), type: .tekufaTime))
                    addTekufaLength(tekufa, dateFormatter)
                }
            }
            jewishCalendar.forward()
            let checkTomorrowForTekufa = jewishCalendar.getTekufaAsDate(shouldMinus21Minutes: true)
            if checkTomorrowForTekufa != nil {
                if locationCalendar.isDate(checkTomorrowForTekufa!, inSameDayAs: userChosenDate) {
                    zmanimList.append(ZmanListEntry(title: "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: checkTomorrowForTekufa!), type: .tekufaTime))
                    addTekufaLength(checkTomorrowForTekufa, dateFormatter)
                }
            }
        } else {
            let tekufa = jewishCalendar.getTekufaAsDate()
            if tekufa != nil {
                if locationCalendar.isDate(tekufa!, inSameDayAs: userChosenDate) {
                    zmanimList.append(ZmanListEntry(title: "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: tekufa!), type: .tekufaTime))
                }
            }
            jewishCalendar.forward()
            let checkTomorrowForTekufa = jewishCalendar.getTekufaAsDate()
            if checkTomorrowForTekufa != nil {
                if locationCalendar.isDate(checkTomorrowForTekufa!, inSameDayAs: userChosenDate) {
                    zmanimList.append(ZmanListEntry(title: "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: checkTomorrowForTekufa!), type: .tekufaTime))
                }
            }
            jewishCalendar.workingDate = userChosenDate //reset
            
            let tekufaAH = jewishCalendar.getTekufaAsDate(shouldMinus21Minutes: true)
            if tekufaAH != nil {
                if locationCalendar.isDate(tekufaAH!, inSameDayAs: userChosenDate) {
                    zmanimList.append(ZmanListEntry(title: "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: tekufaAH!), type: .tekufaTime))
                }
            }
            jewishCalendar.forward()
            let checkTomorrowForAHTekufa = jewishCalendar.getTekufaAsDate(shouldMinus21Minutes: true)
            if checkTomorrowForAHTekufa != nil {
                if locationCalendar.isDate(checkTomorrowForAHTekufa!, inSameDayAs: userChosenDate) {
                    zmanimList.append(ZmanListEntry(title: "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: checkTomorrowForAHTekufa!), type: .tekufaTime))
                }
            }
            var earlierTekufa = tekufaAH
            if earlierTekufa == nil {
                earlierTekufa = checkTomorrowForAHTekufa
            }
            var laterTekufa = tekufa
            if laterTekufa == nil {
                laterTekufa = checkTomorrowForTekufa
            }
            if earlierTekufa != nil && laterTekufa != nil && locationCalendar.isDate(earlierTekufa!, inSameDayAs: userChosenDate) {
                let halfHourBefore = earlierTekufa!.addingTimeInterval(-1800)
                let halfHourAfter = laterTekufa!.addingTimeInterval(1800)
                if Locale.isHebrewLocale() {
                    zmanimList.append(ZmanListEntry(title: "Tekufa Length: ".localized()
                        .appending(dateFormatter.string(from: halfHourAfter))
                        .appending(" - ")
                        .appending(dateFormatter.string(from: halfHourBefore)), type: .tekufaLength))
                } else {
                    zmanimList.append(ZmanListEntry(title: "Tekufa Length: ".localized()
                        .appending(dateFormatter.string(from: halfHourBefore))
                        .appending(" - ")
                        .appending(dateFormatter.string(from: halfHourAfter)), type: .tekufaLength))
                }
            }
        }
        jewishCalendar.workingDate = userChosenDate //reset
        
        zmanimList = ZmanimFactory.addZmanim(list: zmanimList, defaults: defaults, zmanimCalendar: zmanimCalendar.copy(), jewishCalendar: jewishCalendar.copy(), add66Misheyakir: add66Misheyakir)
        
        if !useWeeklyView {
            let fastStarts = zmanimList.first(where: {$0.type == .fastStartsTishaBavZman}) ?? ZmanListEntry(title: "")
            let fastStartsNonTish = zmanimList.first(where: {$0.type == .fastStartsNonTishaBavZman}) ?? ZmanListEntry(title: "")
            
            zmanimList = zmanimList
                .removing(fastStarts)
                .removing(fastStartsNonTish)
        }
        
        zmanimList.append(ZmanListEntry(title: jewishCalendar.getSeasonalPrayerChanges(), type: .seasonalPrayerChanges))
        
        zmanimList.append(ZmanListEntry(
            title: "Shaah Zemanit GR\"A: ".localized() + formatZmanitHours(zmanimCalendar.getShaahZmanisGRA()),
            type: .shaahZmanitGRA
        ))

        if defaults.bool(forKey: "LuachAmudeiHoraah") {
            let amudeiHoraahTI = zmanimCalendar.getTemporalHour(
                startOfDay: zmanimCalendar.getAlosAmudeiHoraah(),
                endOfDay: zmanimCalendar.getTzais72ZmanisAmudeiHoraah()
            )
            zmanimList.append(ZmanListEntry(
                title: "Shaah Zemanit MG\"A (A\"H): ".localized() + formatZmanitHours(amudeiHoraahTI),
                type: .shaahZmanitMGA
            ))
        } else {
            zmanimList.append(ZmanListEntry(
                title: "Shaah Zemanit MG\"A (O\"H): ".localized() + formatZmanitHours(zmanimCalendar.getShaahZmanis72MinutesZmanis()),
                type: .shaahZmanitMGA
            ))
        }

        if defaults.bool(forKey: "ShowLeapYear") {
            zmanimList.append(ZmanListEntry(title: (jewishCalendar.isJewishLeapYear() ? "This year is a Jewish leap year!" : "This year is not a Jewish leap year!").localized(), type: .leapYear))
        }
        if defaults.bool(forKey: "ShowDST") {
            zmanimList.append(ZmanListEntry(title: getDSTStatus(), type: .dst))
        }
        if defaults.bool(forKey: "showShmita") {
            switch (jewishCalendar.getYearOfShmitaCycle()) {
            case 1:
                zmanimList.append(ZmanListEntry(title: "First year of Shemita".localized(), type: .shmitaYear))
                break;
            case 2:
                zmanimList.append(ZmanListEntry(title: "Second year of Shemita".localized(), type: .shmitaYear))
                break;
            case 3:
                zmanimList.append(ZmanListEntry(title: "Third year of Shemita".localized(), type: .shmitaYear))
                break;
            case 4:
                zmanimList.append(ZmanListEntry(title: "Fourth year of Shemita".localized(), type: .shmitaYear))
                break;
            case 5:
                zmanimList.append(ZmanListEntry(title: "Fifth year of Shemita".localized(), type: .shmitaYear))
                break;
            case 6:
                zmanimList.append(ZmanListEntry(title: "Sixth year of Shemita".localized(), type: .shmitaYear))
                break;
            default:
                zmanimList.append(ZmanListEntry(title: "This year is a Shemita year".localized(), type: .shmitaYear))
                break;
            }
        }
        if defaults.bool(forKey: "ShowElevation") {
            zmanimList.append(ZmanListEntry(title: "Elevation".localized() + ": \(elevation) " + "meters".localized(), type: .elevationValue))
        }
    }

    func getDSTStatus() -> String {
        let startOfDay = locationCalendar.startOfDay(for: userChosenDate)
        let endOfDay = locationCalendar.date(byAdding: .day, value: 1, to: startOfDay) ?? startOfDay.addingTimeInterval(86400)
        let isDSTAtStartOfDay = timezone.isDaylightSavingTime(for: startOfDay)
        if let transition = timezone.nextDaylightSavingTimeTransition(after: startOfDay.addingTimeInterval(-1)), transition < endOfDay {
            return (isDSTAtStartOfDay ? "Daylight Savings Time is off" : "Daylight Savings Time is on").localized()
                + (Locale.isHebrewLocale() ? " ב " : " at ")
                + transition.format(defaults: defaults, timezone: timezone, secondTreatment: .roundEarlier)
        }
        return (isDSTAtStartOfDay ? "Daylight Savings Time is on" : "Daylight Savings Time is off").localized()
    }
    
    /// A Gregorian calendar in the chosen location's time zone, for "same day" and "today" checks.
    /// Calendar.current uses the phone's time zone, which is wrong when viewing a location in another time zone.
    var locationCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        return calendar
    }

    /// The Hebrew calendar in the chosen location's time zone.
    var locationHebrewCalendar: Calendar {
        var calendar = Calendar(identifier: .hebrew)
        calendar.timeZone = timezone
        return calendar
    }

    func formatZmanitHours(_ ti: TimeInterval?) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        // Check if the calculation returned a valid, finite number (not NaN or Infinity)
        guard let seconds = ti, !seconds.isNaN && !seconds.isInfinite else {
            return "XX:XX"
        }
        return formatter.string(from: TimeInterval(seconds)) ?? "XX:XX"
    }
    
    private func getMoonSummary(start: Date, dawn: Date) -> String {
        NotificationManager.moonSummary(latitude: lat, longitude: long, timeZone: timezone, start: start, dawn: dawn)
    }
    
    func addTekufaLength(_ tekufa: Date?, _ dateFormatter: DateFormatter) {
        let halfHourBefore = tekufa!.addingTimeInterval(-1800)
        let halfHourAfter = tekufa!.addingTimeInterval(1800)
        if Locale.isHebrewLocale() {
            zmanimList.append(ZmanListEntry(title: "Tekufa Length: ".localized()
                .appending(dateFormatter.string(from: halfHourAfter))
                .appending(" - ")
                .appending(dateFormatter.string(from: halfHourBefore))))
        } else {
            zmanimList.append(ZmanListEntry(title: "Tekufa Length: ".localized()
                .appending(dateFormatter.string(from: halfHourBefore))
                .appending(" - ")
                .appending(dateFormatter.string(from: halfHourAfter))))
        }
    }
    
//    func doesTekufaOccurToday() -> Bool {
//        let tekufaSetting = defaults.integer(forKey: "tekufaOpinion")
//        if (tekufaSetting == 0 && !defaults.bool(forKey: "LuachAmudeiHoraah")) || tekufaSetting == 1 { // 0 is default
//            let tekufa = jewishCalendar.getTekufaAsDate()
//            if tekufa != nil {
//                if Calendar.current.isDate(tekufa!, inSameDayAs: userChosenDate) {
//                    return true
//                }
//            }
//            jewishCalendar.forward()
//            let checkTomorrowForTekufa = jewishCalendar.getTekufaAsDate()
//            if checkTomorrowForTekufa != nil {
//                if Calendar.current.isDate(checkTomorrowForTekufa!, inSameDayAs: userChosenDate) {
//                    return true
//                }
//            }
//            jewishCalendar.workingDate = userChosenDate //reset
//        } else if tekufaSetting == 2 || (tekufaSetting == 0 && defaults.bool(forKey: "LuachAmudeiHoraah")) {
//            let tekufa = jewishCalendar.getTekufaAsDate(shouldMinus21Minutes: true)
//            if tekufa != nil {
//                if Calendar.current.isDate(tekufa!, inSameDayAs: userChosenDate) {
//                    return true
//                }
//            }
//            jewishCalendar.forward()
//            let checkTomorrowForTekufa = jewishCalendar.getTekufaAsDate(shouldMinus21Minutes: true)
//            if checkTomorrowForTekufa != nil {
//                if Calendar.current.isDate(checkTomorrowForTekufa!, inSameDayAs: userChosenDate) {
//                    return true
//                }
//            }
//            jewishCalendar.workingDate = userChosenDate //reset
//        } else {
//            let tekufa = jewishCalendar.getTekufaAsDate()
//            if tekufa != nil {
//                if Calendar.current.isDate(tekufa!, inSameDayAs: userChosenDate) {
//                    return true
//                }
//            }
//            jewishCalendar.forward()
//            let checkTomorrowForTekufa = jewishCalendar.getTekufaAsDate()
//            if checkTomorrowForTekufa != nil {
//                if Calendar.current.isDate(checkTomorrowForTekufa!, inSameDayAs: userChosenDate) {
//                    return true
//                }
//            }
//            jewishCalendar.workingDate = userChosenDate //reset
//            
//            let tekufaAH = jewishCalendar.getTekufaAsDate(shouldMinus21Minutes: true)
//            if tekufaAH != nil {
//                if Calendar.current.isDate(tekufaAH!, inSameDayAs: userChosenDate) {
//                    return true
//                }
//            }
//            jewishCalendar.forward()
//            let checkTomorrowForAHTekufa = jewishCalendar.getTekufaAsDate(shouldMinus21Minutes: true)
//            if checkTomorrowForAHTekufa != nil {
//                if Calendar.current.isDate(checkTomorrowForAHTekufa!, inSameDayAs: userChosenDate) {
//                    return true
//                }
//            }
//            jewishCalendar.workingDate = userChosenDate //reset
//        }
//        return false
//    }
    
    /// A new calendar for the place and the current settings (ROYZmanim: the data in memory or stored, no network), on the
    /// date shown, then loads newer data in the background (loadZmanimData) unless `loadData` is false.
    func recreateZmanimCalendar(loadData: Bool = true) {
        let geoLocation = GeoLocation(locationName: locationName, latitude: lat, longitude: long, elevation: elevation, timeZone: timezone.corrected())
        let calendar = ROYZmanim.calendar(geoLocation: geoLocation, defaults: defaults)
        calendar.localDate = zmanimCalendar.localDate // keep the date shown
        zmanimCalendar = calendar
        GlobalStruct.geoLocation = geoLocation
        ROYZmanim.currentGeoLocation = geoLocation
        // the calendar decides elevation (the user's choice, else the base level, else Israel); show what it decided
        GlobalStruct.useElevation = calendar.resolvedUseElevation
        useElevation = GlobalStruct.useElevation
        if loadData {
            loadZmanimData()
        }
    }

    /// The key of a load: the place and every setting the data depend on.
    private func loadKey(for geoLocation: GeoLocation) -> String {
        "\(geoLocation.getLatitude()),\(geoLocation.getLongitude())|\(ROYZmanim.settings(defaults: defaults).hashValue)"
    }

    /// Loads the place's weather, terrain and haze data in the background (the stored data while current, else the network),
    /// then computes the shown day's visible sunrise, redraws the list and refreshes the widgets, the notifications and the
    /// watch, and computes the next week ahead. Cheap when the data in memory is current.
    func loadZmanimData(force: Bool = false) {
        guard lat != 0 || long != 0 else { return } // no place yet
        let geoLocation = zmanimCalendar.geoLocation
        let key = loadKey(for: geoLocation)
        if !force && dataLoadKey == key {
            return // already loading this
        }
        dataLoadKey = key
        let defaults = self.defaults
        let shownDate = zmanimCalendar.workingDate
        Task { @MainActor in
            await ROYZmanim.load(geoLocation: geoLocation, defaults: defaults, force: force, quick: true)
            // the shown day's visible sunrise, off the main thread (tens of milliseconds of ray tracing)
            var computedVisibleSunrise = false
            if !ROYZmanim.calendar(geoLocation: geoLocation, date: shownDate, defaults: defaults).hasVisibleSunrise {
                calculatingVisibleSunrise = true
                refreshDataStatus()
                await ROYZmanim.prefetch(geoLocation: geoLocation, from: shownDate, days: 1, defaults: defaults)
                calculatingVisibleSunrise = false
                computedVisibleSunrise = true
            }
            if dataLoadKey == key {
                dataLoadKey = nil
            }
            guard key == loadKey(for: zmanimCalendar.geoLocation) else {
                refreshDataStatus()
                return // the place or the settings changed meanwhile: that load shows its own
            }
            zmanimDataDidLoad(computedVisibleSunrise: computedVisibleSunrise)
            if zmanimCalendar.geoLocation.getElevation() != geoLocation.getElevation() {
                // a new place's elevation was found meanwhile: its own base level is loaded too (the rest is in memory)
                loadZmanimData()
                return
            }
            await ROYZmanim.prefetch(geoLocation: geoLocation, days: 7, defaults: defaults) // the week ahead (widgets, notifications)
        }
    }

    /// After a load: when the data are new, the elevation default (it may depend on the base level that just loaded), the
    /// list, the widgets, the notifications and the watch follow them. A visible sunrise just computed from the same data
    /// redraws the list only.
    private func zmanimDataDidLoad(computedVisibleSunrise: Bool = false) {
        let calendar = ROYZmanim.calendar(geoLocation: zmanimCalendar.geoLocation, defaults: defaults)
        let context = ObjectIdentifier(calendar.context)
        if let failedAt = ROYZmanim.lastFailure(geoLocation: zmanimCalendar.geoLocation), failedAt != lastFailureShown,
           Date().timeIntervalSince1970 * 1000 - failedAt < 60_000, !shabbatMode, dataStatusDismissedPlace != dataStatusPlace {
            // once: the download failed, and the times shown are from the saved data (Android's refraction_update_failed)
            lastFailureShown = failedAt
            dataStatus = ROYZmanim.updateFailedText
            dataStatusIsLoading = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                if dataStatus == ROYZmanim.updateFailedText && !dataStatusIsLoading {
                    dataStatus = nil
                    refreshDataStatus()
                }
            }
        } else {
            refreshDataStatus()
        }
        guard context != lastLoadedContext else {
            if computedVisibleSunrise {
                recreateZmanimCalendar(loadData: false)
                setNextUpcomingZman()
                updateZmanimList()
            }
            return
        }
        lastLoadedContext = context
        let usedElevation = defaults.bool(forKey: ElevationSetting.effectiveKey)
        if defaults.applyUseElevationDefault() != usedElevation {
            resolveElevation() // the elevation default changed (a base level was found): look up or drop the height
        }
        recreateZmanimCalendar(loadData: false)
        syncCalendarDates()
        setNextUpcomingZman()
        updateZmanimList()
        WidgetZmanimSync.refresh(geoLocation: zmanimCalendar.geoLocation, defaults: defaults)
        NotificationManager.instance.initializeLocationObjectsAndSetNotifications()
        let locationName = self.locationName
        WatchZmanimSync.refresh(geoLocation: zmanimCalendar.geoLocation, defaults: defaults) {
            sessionManager.sendSettings(locationName: locationName)
        }
    }

    /// The list header's status line from the data's state: downloading, computing the visible sunrise, or nothing.
    func refreshDataStatus() {
        guard (lat != 0 || long != 0) && !shabbatMode && dataStatusDismissedPlace != dataStatusPlace else {
            dataStatus = nil
            dataStatusIsLoading = false
            return
        }
        if let text = ROYZmanim.statusText(geoLocation: zmanimCalendar.geoLocation, defaults: defaults) {
            dataStatus = text
            dataStatusIsLoading = true
        } else if calculatingVisibleSunrise {
            dataStatus = ROYZmanim.calculatingSunriseText
            dataStatusIsLoading = true
        } else if dataStatus == ROYZmanim.updateFailedText && !dataStatusIsLoading {
            return // the failure message stays up for its few seconds
        } else {
            dataStatus = nil
            dataStatusIsLoading = false
        }
    }
    
    private var dataStatusPlace: String { "\(lat),\(long)" }

    /// Tapping the pill: closes it for this place.
    private func dismissDataStatus() {
        dataStatusDismissedPlace = dataStatusPlace
        withAnimation { dataStatus = nil }
        dataStatusIsLoading = false
    }

    func setNextUpcomingZman() {
        nextUpcomingZman = ZmanimFactory.upcomingZmanim(count: 1, defaults: defaults, zmanimCalendar: zmanimCalendar, jewishCalendar: jewishCalendar, add66Misheyakir: useWeeklyView).first?.zman
        // today's visible sunrise was asked for above: tomorrow's is computed after it (in the background), ready for a swipe to the next day
        let tomorrow = zmanimCalendar.copy()
        tomorrow.workingDate = Date().addingTimeInterval(86400)
        _ = tomorrow.getHaNetz()
    }
    
    func createBackgroundThreadForNextUpcomingZman() {
        timerForNextZman?.invalidate() // only ever keep one timer, even if the screen appears again
        setNextUpcomingZman()
        updateZmanimList()
        // There may be no upcoming zman at all, e.g. during polar day/night. Check again in an hour instead of crashing.
        let secondsUntilNextZman = nextUpcomingZman.map { max(0, $0.timeIntervalSinceNow) } ?? 3600
        timerForNextZman = Timer.scheduledTimer(withTimeInterval: secondsUntilNextZman + 1, repeats: false) { _ in
            createBackgroundThreadForNextUpcomingZman()
        }
    }
    
    func syncCalendarDates() {//with userChosenDate
        zmanimCalendar.workingDate = userChosenDate
        jewishCalendar.workingDate = userChosenDate
        GlobalStruct.jewishCalendar.workingDate = userChosenDate
    }
    
    func setNotificationsDefaults() {
        defaults.set(false, forKey: "showDayOfOmer")
        defaults.set(false, forKey: "zmanim_notifications")
        defaults.set(false, forKey: "zmanim_notifications_on_shabbat")
        defaults.set(true, forKey: "omerNotifications")
        
        defaults.set(false, forKey: "NotifyAlot Hashachar")
        defaults.set(false, forKey: "NotifyTalit And Tefilin")
        defaults.set(false, forKey: "NotifySunrise")
        defaults.set(true, forKey: "NotifySof Zman Shma MGA")
        defaults.set(true, forKey: "NotifySof Zman Shma GRA")
        defaults.set(true, forKey: "NotifySof Zman Tefila")
        defaults.set(true, forKey: "NotifyAchilat Chametz")
        defaults.set(true, forKey: "NotifyBiur Chametz")
        defaults.set(false, forKey: "NotifyChatzot")
        defaults.set(false, forKey: "NotifyMincha Gedolah")
        defaults.set(false, forKey: "NotifyMincha Ketana")
        defaults.set(false, forKey: "NotifyPlag HaMincha Yalkut Yosef")
        defaults.set(false, forKey: "NotifyPlag HaMincha Halacha Berurah")
        defaults.set(true, forKey: "NotifyCandle Lighting")
        defaults.set(true, forKey: "NotifySunset")
        defaults.set(true, forKey: "NotifyTzeit Hacochavim")
        defaults.set(true, forKey: "NotifyTzeit Hacochavim (Stringent)")
        defaults.set(true, forKey: "NotifyFast Ends")
        defaults.set(false, forKey: "NotifyShabbat Ends")
        defaults.set(false, forKey: "NotifyRabbeinu Tam")
        defaults.set(false, forKey: "NotifyChatzot Layla")
        
        defaults.set(-1, forKey: "Alot Hashachar")
        defaults.set(-1, forKey: "Talit And Tefilin")
        defaults.set(-1, forKey: "Sunrise")
        defaults.set(15, forKey: "Sof Zman Shma MGA")
        defaults.set(15, forKey: "Sof Zman Shma GRA")
        defaults.set(15, forKey: "Sof Zman Tefila")
        defaults.set(15, forKey: "Achilat Chametz")
        defaults.set(15, forKey: "Biur Chametz")
        defaults.set(20, forKey: "Chatzot")
        defaults.set(-1, forKey: "Mincha Gedolah")
        defaults.set(-1, forKey: "Mincha Ketana")
        defaults.set(-1, forKey: "Plag HaMincha Yalkut Yosef")
        defaults.set(-1, forKey: "Plag HaMincha Halacha Berurah")
        defaults.set(15, forKey: "Candle Lighting")
        defaults.set(15, forKey: "Sunset")
        defaults.set(15, forKey: "Tzeit Hacochavim")
        defaults.set(15, forKey: "Tzeit Hacochavim (Stringent)")
        defaults.set(15, forKey: "Fast Ends")
        defaults.set(-1, forKey: "Shabbat Ends")
        defaults.set(0, forKey: "Rabbeinu Tam")
        defaults.set(-1, forKey: "Chatzot Layla")
    }
    
    /// How long to wait before asking for the device location again after it failed.
    static let locationRetryDelay: TimeInterval = 30
    private static var locationRetryPending = false
    private static var updateChecked = false
    private static var lastLocationName: String?

    func getUserLocation() {
        // Until the device location comes in (or if it never does), show the last device location we found instead of
        // latitude/longitude 0, which showed Greenwich times with no location name.
        if !didLocationUpdate && lat == 0 && long == 0, let saved = NotificationManager.lastDeviceLocation() {
            lat = saved.latitude
            long = saved.longitude
            timezone = saved.timeZone
            locationName = saved.name
            recreateZmanimCalendar()
            resolveElevation()
            zmanimCalendar.geoLocation.elevation = elevation
            listPlace = shownPlace
            jewishCalendar = JewishCalendar(workingDate: Date(), timezone: timezone, inIsrael: defaults.bool(forKey: "inIsrael"), useModernHolidays: true)
            GlobalStruct.jewishCalendar = jewishCalendar
            syncCalendarDates()
            setNextUpcomingZman()
            updateZmanimList()
        }

        // The callback comes on the main thread. Everything here changes the screen's state, which must only happen on the main thread
        // (it used to run on a background queue, and SwiftUI could lose those changes, leaving the screen at latitude/longitude 0).
        LocationManager.shared.getUserLocation { location in
            if let location {
                lat = location.coordinate.latitude
                long = location.coordinate.longitude
                timezone = TimeZone.current.corrected()
                recreateZmanimCalendar()
                defaults.set(timezone.identifier, forKey: "timezone")
                defaults.set(false, forKey: "useZipcode")
                defaults.set(false, forKey: "useAdvanced")
                LocationManager.shared.resolveLocationName(with: location) { [self] locationName in
                    // If the lookup failed (offline, or Apple refusing too many lookups), keep the saved name when we are still in the same place.
                    self.locationName = locationName ?? NotificationManager.savedDeviceLocationName(near: location) ?? ""
                    zmanimCalendar.geoLocation.locationName = self.locationName
                    NotificationManager.saveLastDeviceLocation(latitude: lat, longitude: long, timeZone: timezone, name: self.locationName)
                    resolveElevation()
                    zmanimCalendar.geoLocation.elevation = self.elevation
                    jewishCalendar = JewishCalendar(workingDate: Date(), timezone: timezone, inIsrael: defaults.bool(forKey: "inIsrael"), useModernHolidays: true)
                    GlobalStruct.jewishCalendar = jewishCalendar
                    resetDateIfLocationChanged()
                    userChosenDate = GlobalStruct.userChosenDate
                    syncCalendarDates()
                    setNextUpcomingZman()
                    updateZmanimList()
                    didLocationUpdate = true
                    rebuildListIfPlaceChanged()
                    NotificationManager.instance.requestAuthorization()
                    NotificationManager.instance.initializeLocationObjectsAndSetNotifications()
                    sessionManager.sendSettings(locationName: self.locationName)
                }
            } else {
                print("location is nil. Try again later if we do not have a location name")
                locationFailed = true
                // If the user denied location access, retrying can never work until they change it, so do not retry at all.
                // Otherwise (e.g. no GPS fix yet) wait a bit before asking again instead of retrying in a tight loop.
                let status = CLLocationManager().authorizationStatus
                let canRetry = status != .denied && status != .restricted && CLLocationManager.locationServicesEnabled()
                // Retry until we get a live location (the name may already be filled in from the saved location).
                if !didLocationUpdate && canRetry && !Self.locationRetryPending {
                    Self.locationRetryPending = true // only schedule one retry at a time
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.locationRetryDelay) {
                        Self.locationRetryPending = false
                        if !didLocationUpdate {
                            getUserLocation()
                        }
                    }
                }
            }
        }
    }
    
    private struct ListPlace: Equatable {
        let latitude: Double
        let longitude: Double
        let timeZone: String
        let name: String
    }

    /// Set up, but no place was ever found and the phone is still looking: the times would be for latitude/longitude 0.
    private var isWaitingForPlace: Bool {
        listPlace == nil && !locationFailed && defaults.bool(forKey: "isSetup")
    }

    private var shownPlace: ListPlace {
        ListPlace(latitude: lat, longitude: long, timeZone: timezone.identifier, name: locationName)
    }

    @ViewBuilder
    private var placeholderWhileLocating: some View {
        if isWaitingForPlace { ZmanimPlaceholder(isWeekly: useWeeklyView) }
    }

    /// Rebuilds the list from scratch (back at the top) only when the place is another one than it was built for. The device
    /// location is asked for more than once per opening and mostly finds the same place: then the rows and the scroll
    /// position are kept, and only the times in them are updated.
    private func rebuildListIfPlaceChanged() {
        guard shownPlace != listPlace else { return }
        listPlace = shownPlace
        forceUpdate += 1
    }

    func resolveElevation() {
        if locationName.isEmpty {
            locationName = "Lat: " + String(lat) + " Long: " + String(long)
            if defaults.bool(forKey: "setElevationToLastKnownLocation") {
                self.elevation = self.defaults.double(forKey: "elevation" + (defaults.string(forKey: "lastKnownLocation") ?? ""))
                return
            }
        }
        if GroundElevation.hasUsableElevation(defaults, locationName) {//if we have been here before, use the elevation saved for this location
            if self.defaults.bool(forKey: "useElevation") {
                self.elevation = self.defaults.double(forKey: "elevation" + self.locationName)
                // an AWS stand-in: asked of the server again in the background (didChange then recomputes)
                GroundElevation.refreshTemporary(defaults, name: locationName, latitude: lat, longitude: long)
            } else {
                self.elevation = 0
            }
        } else {//never set, or stored before it came from the refraction server: get the elevation from online
            if self.defaults.bool(forKey: "useElevation") {
                self.getElevationFromOnline()
            } else {
                self.elevation = 0//undo any previous values
            }
        }
    }
    
    func getElevationFromOnline() {
        GroundElevation.lookUpAndStore(defaults, name: locationName, latitude: lat, longitude: long) { ground in
            // every source failed (offline): keep the current elevation; nothing new was saved, so the next time tries again
            guard let ground else { return }
            self.elevation = ground
            self.recreateZmanimCalendar()
            self.jewishCalendar = JewishCalendar(workingDate: Date(), timezone: self.timezone, inIsrael: self.defaults.bool(forKey: "inIsrael"), useModernHolidays: true)
            self.syncCalendarDates()
            self.setNextUpcomingZman()
            self.updateZmanimList()
            self.sessionManager.sendSettings(locationName: self.locationName)
        }
    }
    
    func refreshTable() {
        if defaults.bool(forKey: "useAdvanced") {
            setLocation(defaultsLN: "advancedLN", defaultsLat: "advancedLat", defaultsLong: "advancedLong", defaultsTimezone: "advancedTimezone")
        } else if defaults.bool(forKey: "useLocation1") {
            setLocation(defaultsLN: "location1", defaultsLat: "location1Lat", defaultsLong: "location1Long", defaultsTimezone: "location1Timezone")
        } else if defaults.bool(forKey: "useLocation2") {
            setLocation(defaultsLN: "location2", defaultsLat: "location2Lat", defaultsLong: "location2Long", defaultsTimezone: "location2Timezone")
        } else if defaults.bool(forKey: "useLocation3") {
            setLocation(defaultsLN: "location3", defaultsLat: "location3Lat", defaultsLong: "location3Long", defaultsTimezone: "location3Timezone")
        } else if defaults.bool(forKey: "useLocation4") {
            setLocation(defaultsLN: "location4", defaultsLat: "location4Lat", defaultsLong: "location4Long", defaultsTimezone: "location4Timezone")
        } else if defaults.bool(forKey: "useLocation5") {
            setLocation(defaultsLN: "location5", defaultsLat: "location5Lat", defaultsLong: "location5Long", defaultsTimezone: "location5Timezone")
        } else if defaults.bool(forKey: "useZipcode") {
            setLocation(defaultsLN: "locationName", defaultsLat: "lat", defaultsLong: "long", defaultsTimezone: "timezone")
        } else {
            if defaults.bool(forKey: "isSetup") {
                getUserLocation()
            }
        }
        userChosenDate = GlobalStruct.userChosenDate
        syncCalendarDates()
        updateZmanimList()
        checkIfUserIsInIsrael()
    }

    func resetDateIfLocationChanged() {
        if let lastLocationName = Self.lastLocationName, lastLocationName != locationName, !(lastLocationName.hasPrefix("Lat: ") && locationName.hasPrefix("Lat: ")) {
            GlobalStruct.userChosenDate = Date()
        }
        Self.lastLocationName = locationName
    }
    
    func setLocation(defaultsLN:String, defaultsLat:String, defaultsLong:String, defaultsTimezone:String) {
        locationName = defaults.string(forKey: defaultsLN) ?? ""
        lat = defaults.double(forKey: defaultsLat)
        long = defaults.double(forKey: defaultsLong)
        resolveElevation()
        resetDateIfLocationChanged()
        userChosenDate = GlobalStruct.userChosenDate
        timezone = TimeZone(identifier: defaults.string(forKey: defaultsTimezone) ?? TimeZone.current.identifier) ?? TimeZone.current
        listPlace = shownPlace
        recreateZmanimCalendar()
        jewishCalendar = JewishCalendar(workingDate: Date(), timezone: timezone, inIsrael: defaults.bool(forKey: "inIsrael"), useModernHolidays: true)
        GlobalStruct.jewishCalendar = jewishCalendar
        syncCalendarDates()
        setNextUpcomingZman()
        updateZmanimList()
        NotificationManager.instance.requestAuthorization()
        NotificationManager.instance.initializeLocationObjectsAndSetNotifications()
        sessionManager.sendSettings(locationName: locationName)
    }
    
    func syncOldDefaults() {
        let oldDefaults = UserDefaults.standard
        
        if oldDefaults.bool(forKey: "hasBeenSynced") {
            return
        }
        
        if oldDefaults.object(forKey: "isSetup") != nil {
            for (key, value) in oldDefaults.dictionaryRepresentation() {
                defaults.set(value, forKey: key)
            }
        }
        
        oldDefaults.setValue(true, forKey: "hasBeenSynced")
    }
    
    func getShabbatBannerText(isFirstTime:Bool) -> String {
        let jCal = jewishCalendar.copy()
        if isFirstTime {
            jCal.forward()
        }
        
        let isShabbat = jCal.getDayOfWeek() == 7
        
        var bannerText = ""
        
        switch jCal.getYomTovIndex() {
        case JewishCalendar.PESACH:
            bannerText += "PESACH".localized()
            if isShabbat {
                bannerText += "/SHABBAT".localized()
            }
            bannerText += " MODE".localized() + "          "
        case JewishCalendar.SHAVUOS:
            bannerText += "SHAVUOT".localized()
            if isShabbat {
                bannerText += "/SHABBAT".localized()
            }
            bannerText += " MODE".localized() + "          "
        case JewishCalendar.SUCCOS:
            bannerText += "SUCCOT"
            if isShabbat {
                bannerText += "/SHABBAT".localized()
            }
            bannerText += " MODE".localized() + "          "
        case JewishCalendar.SHEMINI_ATZERES:
            bannerText += "SHEMINI ATZERET".localized()
            if isShabbat {
                bannerText += "/SHABBAT".localized()
            }
            bannerText += " MODE".localized() + "          "
        case JewishCalendar.SIMCHAS_TORAH:
            bannerText += "SIMCHAT TORAH".localized()
            if isShabbat {
                bannerText += "/SHABBAT".localized()
            }
            bannerText += " MODE".localized() + "          "
        case JewishCalendar.ROSH_HASHANA:
            bannerText += "ROSH HASHANA".localized()
            if isShabbat {
                bannerText += "/SHABBAT".localized()
            }
            bannerText += " MODE".localized() + "          "
        case JewishCalendar.YOM_KIPPUR:
            bannerText += "YOM KIPPUR".localized()
            if isShabbat {
                bannerText += "/SHABBAT".localized()
            }
            bannerText += " MODE".localized() + "          "
        default:
            bannerText = "SHABBAT MODE          SHABBAT MODE          SHABBAT MODE           SHABBAT MODE          SHABBAT MODE          SHABBAT MODE          SHABBAT MODE          SHABBAT MODE          SHABBAT MODE          SHABBAT MODE          SHABBAT MODE          SHABBAT MODE          ".localized()
        }
        
        return bannerText
    }
    
    func getShabbatBannerColors(isFirstTime:Bool, textOnly: Bool) -> Color {
        let jCal = jewishCalendar.copy()
        if isFirstTime {
            jCal.forward()
        }
                
        var bannerBGColor = Color.black
        var bannerTextColor = Color.white
        
        switch jCal.getYomTovIndex() {
        case JewishCalendar.PESACH:
            bannerBGColor = Color("light_yellow")
            bannerTextColor = .black
        case JewishCalendar.SHAVUOS:
            bannerBGColor = .blue
            bannerTextColor = .white
        case JewishCalendar.SUCCOS:
            bannerBGColor = .green
            bannerTextColor = .black
        case JewishCalendar.SHEMINI_ATZERES:
            bannerBGColor = .green
            bannerTextColor = .black
        case JewishCalendar.SIMCHAS_TORAH:
            bannerBGColor = .green
            bannerTextColor = .black
        case JewishCalendar.ROSH_HASHANA:
            bannerBGColor = .red
            bannerTextColor = .white
        case JewishCalendar.YOM_KIPPUR:
            bannerBGColor = .white
            bannerTextColor = .black
        default:
            bannerBGColor = Color(.darkBlue)
            bannerTextColor = .white
        }
        
        if textOnly {
            return bannerTextColor
        } else {
            return bannerBGColor
        }
    }
    
    func checkIfUserIsInIsrael() {
        if defaults.bool(forKey: "neverAskInIsrael") {
            return
        }
        if !defaults.bool(forKey: "inIsrael") && timezone.corrected().identifier == "Asia/Jerusalem" {
            showInIsraelAlert = true
        }
        
        if defaults.bool(forKey: "inIsrael") && timezone.corrected().identifier != "Asia/Jerusalem" {
            showOutOfIsraelAlert = true
        }
    }
    
    func ZmanimMenu() -> some View {
        Menu {
            Button(action: {
                withAnimation {
                    isFirstTimeForShabbatBanner = true
                    shabbatMode ? endShabbatMode() : startShabbatMode()
                    shabbatMode.toggle()
                }
            }) {
                if shabbatMode {
                    Label("Shabbat/Chag Mode", systemImage: "checkmark")
                } else {
                    Text("Shabbat/Chag Mode")
                }
            }
            if #available(iOS 17.0, *) {
                Button(action: {
                    useWeeklyView.toggle()
                    defaults.set(useWeeklyView, forKey: "useWeeklyView")
                    if useWeeklyView {
                        userChosenDate = startOfWeekSunday(for: userChosenDate)
                        syncCalendarDates()
                    } else {
                        userChosenDate = Date()
                        syncCalendarDates()
                    }
                }) {
                    if useWeeklyView {
                        Label("Weekly View", systemImage: "checkmark")
                    } else {
                        Text("Weekly View")
                    }
                }
            }
//            if #available(iOS 17.0, *) {//TODO hide this button in weeklyview as it will not do anything
//                Button(action: {
//                    useSimpleList.toggle()
//                    defaults.set(simpleList, forKey: "useSimpleList")
//                    updateZmanimList()
//                }) {
//                    if useSimpleList {
//                        Label("Simple List", systemImage: "checkmark")
//                    } else {
//                        Text("Simple List")
//                    }
//                }
//            }
            Button(action: {
                useElevation.toggle()
                defaults.setUseElevationByUser(useElevation) // the ground elevation (not the visible sunrise)
                GlobalStruct.useElevation = useElevation
                resolveElevation()
                recreateZmanimCalendar()
                setNextUpcomingZman()
                updateZmanimList()
                ROYZmanim.dataSettingsChanged() // the other screens draw with it too
                NotificationManager.instance.initializeLocationObjectsAndSetNotifications()
            }) {
                if useElevation {
                    Label("Use Elevation", systemImage: "checkmark")
                } else {
                    Text("Use Elevation")
                }
            }
            Button("Netz Countdown") {
                nextView = .netz
                showNextView = true
            }
            Button("Molad Calculator") {
                nextView = .molad
                showNextView = true
            }
            Button("Jerusalem Direction") {
                nextView = .jerDirection
                showNextView = true
            }
            Divider()
            Button("Setup") {
                GetUserLocationView.loneView = false
                nextView = .setup
                showNextView = true
            }
            Button("Search For A Place") {
                GetUserLocationView.loneView = true
                nextView = .searchForPlace
                showNextView = true
            }
            Button("Website") {
                if let url = URL(string: "https://royzmanim.com/") {
                    UIApplication.shared.open(url)
                }
            }
            Button("Settings") {
                nextView = .settings
                showNextView = true
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.title3)
                .padding(10)
                .background(alignment: .center) {
                    Color.gray.opacity(0.2)
                }
                .clipShape(Circle())
        }
    }
    
    func alerts(view: any View) -> some View {
        let result = view.overlay {
            ZStack {
                ZStack { }
                    .alert("Location Issues".localized(), isPresented: $showLocationServicesDisabledAlert) {
                        Button("Search For A Place".localized()) {
                            GetUserLocationView.loneView = true
                            nextView = .searchForPlace
                            showNextView = true
                        }
                        Button("Dismiss".localized(), role: .cancel) {}
                    } message: {
                        Text("The application is having issues requesting your device's location. Location Services might be disabled or parental controls may be restricting the application. If you would like to use a zipcode/address instead, choose the \"Search For A Place\" option.".localized())
                    }
                ZStack { }
                    .alert("Are you in Israel now?".localized(), isPresented: $showInIsraelAlert) {
                        Button("Yes".localized()) {
                            self.defaults.set(true, forKey: "inIsrael")
                            self.defaults.set(false, forKey: "LuachAmudeiHoraah")
                            let useElevation = self.defaults.applyUseElevationDefault(inIsrael: true) // a choice the user made themselves is kept
                            self.jewishCalendar.inIsrael = true
                            GlobalStruct.jewishCalendar.inIsrael = self.jewishCalendar.inIsrael
                            GlobalStruct.useElevation = useElevation
                            self.useElevation = useElevation
                            self.resolveElevation()
                            self.recreateZmanimCalendar()
                            self.updateZmanimList()
                        }
                        Button("Dismiss".localized(), role: .cancel) {}
                        Button("Do Not Ask Again".localized()) {
                            self.defaults.set(true, forKey: "neverAskInIsrael")
                        }
                    } message: {
                        Text("If you are in Israel, please confirm below.".localized())
                    }
                ZStack { }
                    .alert("Have you left Israel?".localized(), isPresented: $showOutOfIsraelAlert) {
                        Button("Yes".localized()) {
                            self.defaults.set(false, forKey: "inIsrael")
                            self.jewishCalendar.inIsrael = false
                            GlobalStruct.jewishCalendar.inIsrael = false
                            self.defaults.set(true, forKey: "LuachAmudeiHoraah")
                            let useElevation = self.defaults.applyUseElevationDefault(inIsrael: false) // a choice the user made themselves is kept
                            GlobalStruct.useElevation = useElevation
                            self.useElevation = useElevation
                            self.resolveElevation()
                            self.recreateZmanimCalendar()
                            self.updateZmanimList()
                        }
                        Button("Dismiss".localized(), role: .cancel) {}
                        Button("Do Not Ask Again".localized()) {
                            self.defaults.set(true, forKey: "neverAskInIsrael")
                        }
                    } message: {
                        Text("If you have left Israel, please confirm below.".localized())
                    }
                ZStack { }
                    .alert("New version".localized(), isPresented: $showAppUpdateAlert) {
                        Button("Update".localized()) {
                            guard let url = URL(string: appStoreURL ?? "") else {
                                return
                            }
                            UIApplication.shared.open(url, options: [:], completionHandler: nil)
                        }
                        Button("Not now".localized(), role: .cancel) {}
                    } message: {
                        Text("A new version of our app is available on the App Store. Update now!".localized())
                    }
                ZStack {
                    if datePickerIsVisible {
                        VStack {
                            DatePicker("", selection: $userChosenDate, displayedComponents: .date)
                                .labelsHidden()
                                .datePickerStyle(.graphical)
                                .onChange(of: userChosenDate) { newValue in
                                    if useWeeklyView {
                                        userChosenDate = startOfWeekSunday(for: userChosenDate)
                                    }
                                    syncCalendarDates()
                                    updateZmanimList()
                                }
                            HStack {
                                Button {
                                    datePickerIsVisible.toggle()
                                    hebrewDatePickerIsVisible.toggle()
                                } label: {
                                    Text("Change Calendar")
                                }
                                Spacer()
                                Button {
                                    datePickerIsVisible.toggle()
                                } label: {
                                    Text("Hide")
                                }
                            }.padding()
                        }.frame(width: 320)
                            .background {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .foregroundColor(Color(UIColor.secondarySystemBackground))
                                    .shadow(radius: 1)
                            }
                    }
                    if hebrewDatePickerIsVisible {
                        VStack {
                            DatePicker("", selection: $userChosenDate, displayedComponents: .date)
                                .labelsHidden()
                                .datePickerStyle(.graphical)
                                .environment(\.locale, Locale(identifier: "he"))
                                .environment(\.calendar, Calendar(identifier: .hebrew))
                                .onChange(of: userChosenDate) { newValue in
                                    if useWeeklyView {
                                        userChosenDate = startOfWeekSunday(for: userChosenDate)
                                    }
                                    syncCalendarDates()
                                    updateZmanimList()
                                }
                            HStack {
                                Button {
                                    hebrewDatePickerIsVisible.toggle()
                                    datePickerIsVisible.toggle()
                                } label: {
                                    Text("Change Calendar")
                                }
                                Spacer()
                                Button {
                                    hebrewDatePickerIsVisible.toggle()
                                } label: {
                                    Text("Hide")
                                }
                            }.padding()
                        }.frame(width: 320)
                            .background {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .foregroundColor(Color(UIColor.secondarySystemBackground))
                                    .shadow(radius: 1)
                            }
                    }
                }
            }
        }
        return AnyView(result)
    }
    
    func monthsYears(hebrew : Bool) -> String {
        // Format the month and the year separately: month names can have spaces in them (e.g. "Adar I"),
        // so splitting "MMMM yyyy" on spaces used to show "I" as the year.
        let monthFormatter = DateFormatter()
        monthFormatter.dateFormat = "MMMM"
        monthFormatter.timeZone = timezone
        let yearFormatter = DateFormatter()
        yearFormatter.dateFormat = "yyyy"
        yearFormatter.timeZone = timezone
        if hebrew {
            monthFormatter.calendar = Calendar(identifier: .hebrew)
            yearFormatter.calendar = Calendar(identifier: .hebrew)
        }
        let sunday = startOfWeekSunday(for: userChosenDate)
        let saturday = sunday.addingTimeInterval(60 * 60 * 24 * 6) // the last day shown in the week (not the next Sunday)

        let sundayMonth = monthFormatter.string(from: sunday)
        let saturdayMonth = monthFormatter.string(from: saturday)
        var month = sundayMonth
        if sundayMonth != saturdayMonth {
            month = sundayMonth + " - " + saturdayMonth
        }
        let sundayYear = yearFormatter.string(from: sunday)
        let saturdayYear = yearFormatter.string(from: saturday)
        var year = sundayYear
        if sundayYear != saturdayYear {
            year = sundayYear + " / " + saturdayYear
        }
        return month + " " + year
    }
    
    func getZmanimForDate(date: Date) -> Array<ZmanListEntry> {
        let zCal = zmanimCalendar.copy()
        zCal.workingDate = date
        let jCal = jewishCalendar.copy()
        jCal.workingDate = date
        return ZmanimFactory.addZmanim(list: [], defaults: defaults, zmanimCalendar: zCal, jewishCalendar: jCal, add66Misheyakir: true, isForWeeklyZmanim: true)
    }
    
    func getAnnouncementsForDate(date: Date, zmanim: Array<ZmanListEntry>) -> Array<String> {
        var announcements: [String] = []
        
        for zman in zmanim {
            if zman.isNoteworthyZman {
                let result = zman.zman?.format(defaults: defaults, timezone: timezone, secondTreatment: zman.secondTreatment) ?? "XX:XX"
                announcements.append(zman.title
                    .appending(defaults.bool(forKey: "isZmanimInHebrew") && Locale.isHebrewLocale() ? ": " : ": ‪")
                    .appending(result))
            }
        }
        
        let jCal = jewishCalendar.copy()
        jCal.workingDate = date
        
        let specialDay = jCal.getSpecialDay(addOmer: true)
        if !specialDay.isEmpty {
            announcements.append(specialDay)
        }
        
        if jCal.isEruvTavshilimMadeToday() {
            announcements.append("Eruv Tavshilin".localized())
        }
        
        if jCal.isPurimMeshulash() {
            announcements.append("No Tachanun in Yerushalayim or a Safek Mukaf Choma".localized())
        }
        
        if (defaults.bool(forKey: "showShabbatMevarchim")) {
            if (jCal.isShabbosMevorchim()) {
                announcements.append("שבת מברכים")
            }
        }
        
        let music = jCal.isOKToListenToMusic()
        if !music.isEmpty {
            announcements.append(music)
        }
        
        let up = jCal.getIsUlChaparatPeshaSaid()
        if !up.isEmpty {
            announcements.append(up)
        }
        
        let hallel = jCal.getHallelOrChatziHallel()
        if !hallel.isEmpty {
            announcements.append(hallel)
        }
        
        let tefilaRules = TefilaRules()

        if (tefilaRules.isMashivHaruachEndDate(jewishCalendar: jCal)) {
            announcements.append("מוריד הטל/ברכנו")
        }

        if (tefilaRules.isMashivHaruachStartDate(jewishCalendar: jCal)) {
            announcements.append("משיב הרוח")
        }

        if (tefilaRules.isVeseinTalUmatarStartDate(jewishCalendar: jCal)) {
            announcements.append("ברך עלינו")
        }
        
        let tachanun = jCal.getTachanun()
        if tachanun == "There is Tachanun today" || tachanun == "אומרים תחנון" {} else {
            announcements.append(tachanun)
        }
        
        let birchatHalevana = jCal.getBirchatLevanaStatus()
        if !birchatHalevana.isEmpty, !birchatHalevana.contains("until"), !birchatHalevana.contains("עד") {
            announcements.append(birchatHalevana)
        }
        
        if jCal.isBirkasHachamah() {
            announcements.append("Birkat Ha'Ḥamah is said today".localized())
        }
        
        if (jCal.tomorrow().getDayOfWeek() == 7
            && jCal.tomorrow().getYomTovIndex() == JewishCalendar.EREV_PESACH) {
            announcements.append("Burn your Ḥametz today".localized())
        }
        
        let dateFormatter = DateFormatter()
        if Locale.isHebrewLocale() {
            dateFormatter.dateFormat = "H:mm"
        } else {
            dateFormatter.dateFormat = "h:mm aa"
        }
        dateFormatter.timeZone = timezone
        let hebrewDateFormatter = HebrewDateFormatter()
        let tekufaSetting = defaults.integer(forKey: "tekufaOpinion")
        if (tekufaSetting == 0 && !defaults.bool(forKey: "LuachAmudeiHoraah")) || tekufaSetting == 1 { // 0 is default
            let tekufa = jCal.getTekufaAsDate()
            if tekufa != nil {
                if locationCalendar.isDate(tekufa!, inSameDayAs: date) {
                    announcements.append("Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jCal).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: tekufa!))
                }
            }
            jCal.forward()
            let checkTomorrowForTekufa = jCal.getTekufaAsDate()
            if checkTomorrowForTekufa != nil {
                if locationCalendar.isDate(checkTomorrowForTekufa!, inSameDayAs: date) {
                    announcements.append("Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jCal).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: checkTomorrowForTekufa!))
                }
            }
        } else if tekufaSetting == 2 || (tekufaSetting == 0 && defaults.bool(forKey: "LuachAmudeiHoraah")) {
            let tekufa = jCal.getTekufaAsDate(shouldMinus21Minutes: true)
            if tekufa != nil {
                if locationCalendar.isDate(tekufa!, inSameDayAs: date) {
                    announcements.append("Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jCal).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: tekufa!))
                }
            }
            jCal.forward()
            let checkTomorrowForTekufa = jCal.getTekufaAsDate(shouldMinus21Minutes: true)
            if checkTomorrowForTekufa != nil {
                if locationCalendar.isDate(checkTomorrowForTekufa!, inSameDayAs: date) {
                    announcements.append("Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jCal).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: checkTomorrowForTekufa!))
                }
            }
        } else {
            let tekufa = jCal.getTekufaAsDate()
            if tekufa != nil {
                if locationCalendar.isDate(tekufa!, inSameDayAs: date) {
                    announcements.append("Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jCal).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: tekufa!))
                }
            }
            jCal.forward()
            let checkTomorrowForTekufa = jCal.getTekufaAsDate()
            if checkTomorrowForTekufa != nil {
                if locationCalendar.isDate(checkTomorrowForTekufa!, inSameDayAs: date) {
                    announcements.append("Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jCal).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: checkTomorrowForTekufa!))
                }
            }
            jCal.workingDate = date //reset
            
            let tekufaAH = jCal.getTekufaAsDate(shouldMinus21Minutes: true)
            if tekufaAH != nil {
                if locationCalendar.isDate(tekufaAH!, inSameDayAs: date) {
                    announcements.append("Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jCal).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: tekufaAH!))
                }
            }
            jCal.forward()
            let checkTomorrowForAHTekufa = jCal.getTekufaAsDate(shouldMinus21Minutes: true)
            if checkTomorrowForAHTekufa != nil {
                if locationCalendar.isDate(checkTomorrowForAHTekufa!, inSameDayAs: date) {
                    announcements.append("Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jCal).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: checkTomorrowForAHTekufa!))
                }
            }
            var earlierTekufa = tekufaAH
            if earlierTekufa == nil {
                earlierTekufa = checkTomorrowForAHTekufa
            }
            var laterTekufa = tekufa
            if laterTekufa == nil {
                laterTekufa = checkTomorrowForTekufa
            }
            if earlierTekufa != nil && laterTekufa != nil && locationCalendar.isDate(earlierTekufa!, inSameDayAs: date) {
                let halfHourBefore = earlierTekufa!.addingTimeInterval(-1800)
                let halfHourAfter = laterTekufa!.addingTimeInterval(1800)
                if Locale.isHebrewLocale() {
                    announcements.append("Tekufa Length: ".localized()
                        .appending(dateFormatter.string(from: halfHourAfter))
                        .appending(" - ")
                        .appending(dateFormatter.string(from: halfHourBefore)))
                } else {
                    announcements.append( "Tekufa Length: ".localized()
                        .appending(dateFormatter.string(from: halfHourBefore))
                        .appending(" - ")
                        .appending(dateFormatter.string(from: halfHourAfter)))
                }
            }
        }
        jCal.workingDate = date //reset
        
        let makam = MakamJCal.getMakamData(jCal: jCal)
        if let path = Bundle.main.path(forResource: Locale.isHebrewLocale() ? "Makam_he" : "Makam", ofType: "json") {
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                let jsonArray = try JSON(data: data).arrayValue.map { $0.stringValue }

                if let makamStr = Self.makamText(makam, names: jsonArray) {
                    announcements.append(makamStr)
                }
            } catch {
                print("Error reading makam.json: \(error)")
            }
        }
        
        return announcements
    }
    
    struct WeeklyDayView: View {
        var userChosenDate: Date
        var hebrewDay: String
        var hebrewDate: String
        var englishDay: String
        var englishDate: String
        var zmanim: [ZmanListEntry]
        var announcements: String
        var defaults: UserDefaults
        var timezone: TimeZone

        /// Whether this day is today in the location's time zone (not the phone's).
        var isToday: Bool {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timezone
            return calendar.isDateInToday(userChosenDate)
        }

        var body: some View {
            HStack(spacing: 0) {
                HStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(zmanim, id: \.self) { zmanEntry in
                                if !zmanEntry.isNoteworthyZman {
                                    Text(
                                        zmanEntry.title
                                            .appending(defaults.bool(forKey: "isZmanimInHebrew") && Locale.isHebrewLocale() ? ": " : ": ‪")
                                            .appending(zmanEntry.zman?.format(defaults: defaults, timezone: timezone, secondTreatment: zmanEntry.secondTreatment) ?? "XX:XX")
                                            .replacingOccurrences(of: "סוף זמן ", with: "")
                                            .replacingOccurrences(of: "Earliest ", with: "")
                                            .replacingOccurrences(of: "Sof Zeman ", with: "")
                                            .replacingOccurrences(of: "Latest ", with: "")
                                            .replacingOccurrences(of: "(", with: "")
                                            .replacingOccurrences(of: ")", with: "")
                                    )
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.5)
                                    .padding(.vertical, 1) // minimal row height
                                    .padding(.horizontal, 2)
                                    Divider().background(Color.primary)
                                }
                            }
                        }
                    }
                    
                    ScrollView {
                        Text(announcements)
                            .font(.system(size: 11, weight: .bold))
                            .padding(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .overlay(Rectangle().stroke(Color.secondary, lineWidth: 1))
                }
                .frame(maxWidth: .infinity)
                .layoutPriority(3)
                
                VStack(spacing: 4) {
                    Text(hebrewDay)
                        .font(.system(size: 16))
                        .frame(maxWidth: .infinity, alignment: .center)
                    
                    Text(hebrewDate)
                        .font(.system(size: 26, weight: .bold))
                        .frame(maxWidth: .infinity, minHeight: 16, alignment: .center)
                    
                    HStack {
                        Text(englishDay)
                            .font(.system(size: 16))
                            .frame(maxWidth: .infinity)
                            .foregroundStyle(isToday ? Color.black : Color.primary)
                            .background(isToday ? Color.init("Gold") : Color.clear)
                        
                        Text(englishDate)
                            .font(.system(size: 16, weight: .bold))
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(minWidth: 80, maxWidth: 100)
                .overlay(Rectangle().stroke(Color.secondary, lineWidth: 1))
            }
            .overlay(Rectangle().stroke(Color.secondary, lineWidth: 1))
            .environment(\.layoutDirection, .leftToRight) // Force LTR
        }
    }
    
    func startOfWeekSunday(for date: Date, calendar: Calendar? = nil) -> Date {
        let calendar = calendar ?? locationCalendar // the week of the chosen location, not of the phone's time zone
        let weekday = calendar.component(.weekday, from: date) // Sunday = 1
        let daysSinceSunday = (weekday + 6) % 7
        return calendar.date(byAdding: .day, value: -daysSinceSunday, to: date)!
    }
    
    /// The place, coordinates, time zone and app version, shown in the place dialog.
    private var locationInfoMessage: String {
        "Location".localized().appending(": \(locationName)\n")
            .appending("Latitude".localized()).appending(": \(lat)\n")
            .appending("Longitude".localized()).appending(": \(long)\n")
            .appending("Elevation".localized()).appending(": \(elevation) ").appending("meters".localized()).appending("\n")
            .appending("Time Zone".localized()).appending(": \(timezone.corrected().identifier)\n")
            .appending("Version: \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0")")
    }

    /// Opens a page Siri was asked for, in place of the one that is open.
    private func open(_ page: AppPage) {
        TabRouter.shared.requestedPage = nil
        guard !shabbatMode else { return }
        zmanInfoRequest = nil
        showShareSheet = false
        switch page {
        case .netz: nextView = .netz
        case .molad: nextView = .molad
        case .jerusalemDirection: nextView = .jerDirection
        case .horizon: nextView = .horizon
        case .elevation: nextView = .setupElevation
        case .settings: nextView = .settings
        case .location:
            GetUserLocationView.loneView = true
            nextView = .searchForPlace
        case .zmanim, .limudim, .siddur:
            showNextView = false
            return
        }
        showNextView = true
    }

    private func changeLocation() {
        GetUserLocationView.loneView = true
        nextView = .searchForPlace
        showNextView = true
    }

    private func setElevation() {
        nextView = .setupElevation
        showNextView = true
    }

    /// Shows the walkthrough's first step if the first setup just finished and the Talit/Tefilin row is in the list (after
    /// the list is laid out, as Android's 500 ms).
    private func startShowcaseIfNeeded() {
        guard showcaseStep == .none, defaults.bool(forKey: ZmanimShowcase.pendingKey), !shabbatMode, !useWeeklyView,
              defaults.object(forKey: "showZmanDialogs") as? Bool ?? true,
              zmanimList.contains(where: { $0.type == .misheyakir60Zman }),
              !zmanimList.contains(where: { $0.type == .misheyakir66Zman }) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard showcaseStep == .none, defaults.bool(forKey: ZmanimShowcase.pendingKey) else { return }
            withAnimation { showcaseStep = .tapTalit }
        }
    }

    /// Done or skipped: not shown again.
    private func finishShowcase() {
        withAnimation { showcaseStep = .none }
        defaults.set(false, forKey: ZmanimShowcase.pendingKey)
    }

    /// Gives the sidebar (a wide iPad) the day shown here.
    private func publishDailySummary() {
        let summary = DailySummary.shared
        summary.locationName = locationName
        summary.dataStatus = dataStatus
        summary.dataStatusIsLoading = dataStatusIsLoading
        summary.weekday = getWeekdayAsString()
        summary.date = Locale.isHebrewLocale() ? getHebrewDateString() : getEnglishDateString()
        summary.otherDate = Locale.isHebrewLocale() ? getEnglishDateString() : getHebrewDateString()
        summary.parasha = getThisWeeksParsha()
        let haftarah = getThisWeeksHaftra()
        summary.haftarahText = haftarah.text
        summary.haftarahSource = haftarah.source
        summary.makam = getThisWeeksMakam()
        summary.locationInfoMessage = locationInfoMessage
        summary.dismissDataStatus = dismissDataStatus
        summary.changeLocation = changeLocation
        summary.setElevation = setElevation
        summary.viewHorizon = {
            nextView = .horizon
            showNextView = true
        }
        summary.shareLocation = { showShareSheet = true }
        summary.showMonthInfo = {
            zmanInfoRequest = ZmanInfoRequest(type: .jewishMonth, title: "", zman: nil,
                                              jewishMonth: jewishCalendar.getJewishMonth(), alternateType: nil)
        }
    }

    func getWeekdayAsString() -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "d MMMM, yyyy"
        dateFormatter.timeZone = timezone
        dateFormatter.dateFormat = "EEEE"
        let hebrewDateFormatter = HebrewDateFormatter()
        hebrewDateFormatter.hebrewFormat = true
        hebrewDateFormatter.setLongWeekFormat(longWeekFormat: true)
        if Locale.isHebrewLocale() {
            return dateFormatter.string(from: zmanimCalendar.workingDate)
        } else {
            return dateFormatter.string(from: zmanimCalendar.workingDate) + " / " + "יום " + hebrewDateFormatter.formatDayOfWeek(jewishCalendar: jewishCalendar)
        }
    }
    
    func getEnglishDateString() -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "d MMMM, yyyy"
        dateFormatter.timeZone = timezone
        var date = dateFormatter.string(from: userChosenDate)
        if locationCalendar.isDateInToday(userChosenDate) {
            date = "Today - ".localized() + date
        }
        return date
    }
    
    func getHebrewDateString() -> String {
        var date = ""
        let hDateFormatter = DateFormatter()
        hDateFormatter.calendar = Calendar(identifier: .hebrew)
        hDateFormatter.timeZone = timezone
        hDateFormatter.dateFormat = "d MMMM, yyyy"
        var hebrewDate = hDateFormatter.string(from: userChosenDate)
            .replacingOccurrences(of: "Heshvan", with: "Ḥeshvan")
            .replacingOccurrences(of: "Tamuz", with: "Tammuz")
        var postSunsetHDate = hDateFormatter.string(from: userChosenDate.addingTimeInterval(86400))
            .replacingOccurrences(of: "Heshvan", with: "Ḥeshvan")
            .replacingOccurrences(of: "Tamuz", with: "Tammuz")
        if Locale.isHebrewLocale() {
            let hebrewDateFormatter = HebrewDateFormatter()
            hebrewDateFormatter.hebrewFormat = true
            hebrewDate = hebrewDateFormatter.format(jewishCalendar: jewishCalendar)
            postSunsetHDate = hebrewDateFormatter.format(jewishCalendar: jewishCalendar.tomorrow())
        }
        if locationCalendar.isDateInToday(userChosenDate) {
            if Date() > zmanimCalendar.getSunset() ?? Date() {
                date = "Post-sunset date:".localized() + " " + postSunsetHDate
            } else {
                date = "Pre-sunset date:".localized() + " " + hebrewDate
            }
        } else {
            date = hebrewDate
        }
        return date
    }
    
    func getThisWeeksParsha() -> String {
        let local = jewishCalendar.copy() // avoid changing the global variable
        while local.getDayOfWeek() != 7 {// forward jewish calendar to saturday
            local.forward()
        }
        let hebrewDateFormatter = HebrewDateFormatter()
        hebrewDateFormatter.hebrewFormat = true
        //now that we are on saturday, check the parasha
        let specialParasha = hebrewDateFormatter.formatSpecialParshah(jewishCalendar: local)
        var parasha = hebrewDateFormatter.formatParshah(parsha: local.getParshah())
        
        if !specialParasha.isEmpty {
            parasha += " / " + specialParasha
        }
        if !parasha.isEmpty {
            return parasha
        } else {
            return "No Weekly Parasha".localized()
        }
    }
    
    func getThisWeeksHaftra() -> HaftarahReading {
        let local = jewishCalendar.copy() // avoid changing the global variable
        while local.getDayOfWeek() != 7 {// forward jewish calendar to saturday
            local.forward()
        }
        return WeeklySephardicHaftarot.getThisWeeksHaftarah(jCal: local)
    }
    
    /// The makam line from the first source that has one, in the Android app's order.
    static func makamText(_ makam: [String: [Makam]], names: [String]) -> String? {
        for source in ["GABRIEL A SHREM 1964 SUHV", "ADES: 24793", "Eliahou Yaaqob DWECK-KESAR"] {
            guard let makamList = makam[source], !makamList.isEmpty else { continue }
            var makamStr = (Locale.isHebrewLocale() ? "מקאם: " : "Makam: ")
            for makamInd in makamList {
                if let index = Makam.allCases.firstIndex(of: makamInd), index < names.count {
                    makamStr += names[index] + " "
                } else {
                    // Fallback if index not found or out of bounds
                    makamStr += "\(makamInd) "
                }
            }
            return makamStr.trimmingCharacters(in: .whitespaces)
        }
        return nil
    }
    
    func getThisWeeksMakam() -> String {
        let local = jewishCalendar.copy() // avoid changing the global variable
        while local.getDayOfWeek() != 7 {// forward jewish calendar to saturday
            local.forward()
        }
        return Self.makamText(on: local)
    }

    static func makamText(on shabbat: JewishCalendar) -> String {
        let makam = MakamJCal.getMakamData(jCal: shabbat)
        if let path = Bundle.main.path(forResource: Locale.isHebrewLocale() ? "Makam_he" : "Makam", ofType: "json") {
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                let jsonArray = try JSON(data: data).arrayValue.map { $0.stringValue }
                
                if let makamStr = makamText(makam, names: jsonArray) {
                    return makamStr
                }
                
            } catch {
                print("Error reading makam.json: \(error)")
            }
        }
        return ""
    }
    
    func getAlotHashacharDateForTomorrow() -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timezone
        let copy = zmanimCalendar.copy()
        copy.workingDate = cal.date(byAdding: .day, value: 1, to: userChosenDate) ?? userChosenDate.addingTimeInterval(86400)
        return copy.getAlotHashachar(defaults: defaults)
    }

    /// The lighting window lines on the Chanukah card. Friday and Motzei Shabbat have their own instructions instead of the usual window.
    @ViewBuilder
    var chanukahLightingTimes: some View {
        let tzeit = zmanimCalendar.getTzeitHacochavim(defaults: defaults)
        let tzeitPlus30 = ComprehensiveZmanimCalendar.getTimeOffset(time: tzeit, offset: Double(30 * ComprehensiveZmanimCalendar.MINUTE_SECONDS))?.format(defaults: defaults, timezone: timezone, secondTreatment: .roundEarlier) ?? ""
        let plag = zmanimCalendar.getPlagHamincha(defaults: defaults)?.format(defaults: defaults, timezone: timezone, secondTreatment: .roundLater) ?? ""
        switch jewishCalendar.getDayOfWeek() {
        case 6: // Friday
            (Text("Light Menorah before Shabbat candles".localized())
                + Text(" (".appending("Earliest:".localized().lowercased()).appending(" ").appending(plag).appending(")"))
                    .font(.subheadline)
                + Text("\n".appending("Leave enough oil to burn until".localized()).appending(" ").appending(tzeitPlus30)))
            .lineLimit(2)
            .minimumScaleFactor(0.5)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
        case 7: // Motzei Shabbat
            (Text("Light after Havdala".localized())
                + Text(" (".appending(zmanimCalendar.getShabbatEnds(defaults: defaults)?.format(defaults: defaults, timezone: timezone, secondTreatment: .roundLater) ?? "").appending(")"))
                    .font(.subheadline)
                + Text(", before Dawn".localized())
                + Text(" (".appending(getAlotHashacharForTomorrow()).appending(")"))
                    .font(.subheadline))
            .lineLimit(2)
            .minimumScaleFactor(0.5)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
        default:
            Text("Ideal:".localized()
                .appending(" ")
                .appending(tzeit?.format(defaults: defaults, timezone: timezone, secondTreatment: .roundLater) ?? "")
                .appending(" - ")
                .appending(tzeitPlus30))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(maxWidth: .infinity, alignment: .center)
            Text("Earliest:".localized()
                .appending(" ")
                .appending(plag)
                .appending(" • ")
                .appending("Latest:".localized())
                .appending(" ")
                .appending(getAlotHashacharForTomorrow()))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }
    
    func getAlotHashacharForTomorrow() -> String {
        getAlotHashacharDateForTomorrow()?.format(defaults: defaults, timezone: timezone, secondTreatment: .roundEarlier) ?? ""
    }
    
    var weeklyDays: some View {
        ForEach(0..<7, id: \.self) { offset in
            let date = startOfWeekSunday(for: userChosenDate).addingTimeInterval(Double(offset) * 86400)
            
            WeeklyDayView(
                userChosenDate: date,
                hebrewDay: hebrewDays[offset],
                hebrewDate: HebrewDateFormatter(useGershGershayim: false).formatHebrewNumber(number: locationHebrewCalendar.component(.day, from: date)),
                englishDay: englishDays[offset],
                englishDate: String(locationCalendar.component(.day, from: date)),
                zmanim: getZmanimForDate(date: date),
                announcements: getAnnouncementsForDate(
                    date: date,
                    zmanim: getZmanimForDate(date: date)
                ).joined(separator: "\n"),
                defaults: defaults,
                timezone: timezone
            )
        }
    }
    
    var weeklyView: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Text(locationName)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .multilineTextAlignment(.center)
                Spacer()
            }
            .overlay(Rectangle().stroke(Color.secondary, lineWidth: 1))
            .id(forceUpdate)
            HStack {
                Text(monthsYears(hebrew: false))
                    .padding(.leading, 4)
                Spacer()
                Text(monthsYears(hebrew: true))
                    .padding(.trailing, 4)
            }
            .lineLimit(1)
            .overlay(Rectangle().stroke(Color.secondary, lineWidth: 1))
            
            weeklyDays
            
            HStack {
                Spacer()
                Text(jewishCalendar.getThisWeeksParasha())
                    .bold()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .multilineTextAlignment(.center)
                Spacer()
            }
            .overlay(Rectangle().stroke(Color.secondary, lineWidth: 1))
            if !jewishCalendar.getThisWeeksHaftara().text.isEmpty {
                HStack {
                    Spacer()
                    Text(Locale.isHebrewLocale() ? "מפטירין" : "Haftarah: \u{202B}"
                        .appending("\(jewishCalendar.getThisWeeksHaftara().text) (\(jewishCalendar.getThisWeeksHaftara().source))"))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .overlay(Rectangle().stroke(Color.secondary, lineWidth: 1))
            }
        }
        .padding(.horizontal, 4)
        .navigationBarTitleDisplayMode(.inline)
    }
    
    struct ZmanInfoRequest: Identifiable {
        let id = UUID()
        let type: ZmanListEntryType
        let title: String
        let zman: Date?
        var jewishMonth: Int = 0
        let alternateType: ZmanListEntryType?
    }
    
    private func runPendingZmanInfoAction() {
        guard let action = pendingZmanInfoAction else { return }
        pendingZmanInfoAction = nil
        switch action {
        case .setupElevation:
            nextView = .setupElevation
        case .showFullText(let prayer):
            GlobalStruct.chosenPrayer = prayer
            nextView = .siddur
        case .showDatePicker:
            withAnimation(.easeInOut) {
                datePickerIsVisible.toggle()
            }
            return
        case .changeLocation:
            GetUserLocationView.loneView = true
            nextView = .searchForPlace
        case .viewHorizon:
            nextView = .horizon
        case .shareLocation:
            showShareSheet = true
            return
        }
        showNextView = true
    }
    
    var simpleListView: some View {
        ScrollViewReader { scrollViewProxy in
            List(zmanimList, id: \.self) { zmanEntry in
                if zmanimList.first?.title == zmanEntry.title // I.E. We are at the top of the list
                    && (!DailySummary.isShown(horizontalSizeClass) || (jewishCalendar.getDayOfChanukah() != 8 && (jewishCalendar.tomorrow().isChanukah() || jewishCalendar.isChanukah()))) { // with the sidebar, only for the Chanukah card
                    HStack(spacing: 0) {
                        Text("")
                            .frame(width: 0, height: 0)
                        VStack(spacing: 16) {
                            if !DailySummary.isShown(horizontalSizeClass) { // on a wide iPad these are in the sidebar
                                Text(locationName)
                                    .bold()
                                    .underline()
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.5)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .onTapGesture {
                                        zmanInfoRequest = ZmanInfoRequest(
                                            type: .location,
                                            title: locationName,
                                            zman: nil,
                                            jewishMonth: 0,
                                            alternateType: nil
                                        )
                                    }
                            
                                if let dataStatus {// the weather / terrain / haze data loading (Android's refraction status banner)
                                    DataStatusPill(text: dataStatus, isLoading: dataStatusIsLoading, onDismiss: dismissDataStatus)
                                        .transition(.opacity)
                                }
                            
                                VStack {// Dates and weekday
                                    Text(getWeekdayAsString())
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.5)
                                        .frame(maxWidth: .infinity, alignment: .center)
                                    Text(Locale.isHebrewLocale() ? getHebrewDateString() : getEnglishDateString())
                                        .font(.title3)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.5)
                                        .frame(maxWidth: .infinity, alignment: .center)
                                    Text(Locale.isHebrewLocale() ? getEnglishDateString() : getHebrewDateString())
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.5)
                                        .frame(maxWidth: .infinity, alignment: .center)
                                }
                                .frame(maxWidth: .infinity)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color(.secondarySystemBackground))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                                )
                                .shadow(
                                    color: Color.black.opacity(0.1),
                                    radius: 4,
                                    x: 0,
                                    y: 2
                                )
                                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                                .listRowBackground(Color.clear)
                                .onTapGesture {
                                    zmanInfoRequest = ZmanInfoRequest(
                                        type: .jewishMonth,
                                        title: "",
                                        zman: nil,
                                        jewishMonth: jewishCalendar.getJewishMonth(),
                                        alternateType: nil
                                    )
                                }
                            
                                VStack {// Parsha, Haftara, and Makam
                                    Text(getThisWeeksParsha())
                                        .font(.custom("Guttman Mantova", size: 20))
                                        .lineLimit(1)
                                        //.minimumScaleFactor(0.8)
                                        .frame(maxWidth: .infinity, alignment: .center)
                                    HStack(spacing: 1) {
                                        Image("megila_icon")
                                            .resizable()
                                            .frame(width: 20, height: 20, alignment: .center)
                                        Text(Locale.isHebrewLocale() ? " מפטירין:" : " Haftarah: \u{202B}")
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.5)
                                        if Locale.isHebrewLocale() {
                                            Text("\(getThisWeeksHaftra().text) ")
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.5)
                                                .padding(.leading, 4)
                                            Text("(\(getThisWeeksHaftra().source))")
                                                .font(.footnote)
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.5)
                                        } else {
                                            Text("(\(getThisWeeksHaftra().source)) ")
                                                .font(.footnote)
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.5)
                                            Text("\(getThisWeeksHaftra().text)")
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.5)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    HStack {
                                        Image("musical_score")
                                            .resizable()
                                            .frame(width: 20, height: 20, alignment: .center)
                                        Text(getThisWeeksMakam())
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.5)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .center)
                                }
                                .frame(maxWidth: .infinity)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color(.secondarySystemBackground))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                                )
                                .shadow(
                                    color: Color.black.opacity(0.1),
                                    radius: 4,
                                    x: 0,
                                    y: 2
                                )
                                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                                .listRowBackground(Color.clear)
                            
                            }
                            if jewishCalendar.getDayOfChanukah() != 8
                                && (jewishCalendar.tomorrow().isChanukah() || jewishCalendar.isChanukah()) {
                                VStack {// Chanuka lighting times
                                    Text("Chanukah - Night ".localized()
                                        .appending(String((jewishCalendar.getDayOfChanukah() == -1 ? 0 : jewishCalendar.getDayOfChanukah()) + 1)))
                                        .bold()
                                        .font(.title3)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.5)
                                        .frame(maxWidth: .infinity, alignment: .center)
                                    chanukahLightingTimes
                                }
                                .frame(maxWidth: .infinity)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color(.secondarySystemBackground))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                                )
                                .shadow(
                                    color: Color.black.opacity(0.1),
                                    radius: 4,
                                    x: 0,
                                    y: 2
                                )
                                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                                .listRowBackground(Color.clear)
                            }
                        }
                    }
                }
                Button {
                    if shabbatMode || !(defaults.object(forKey: "showZmanDialogs") as? Bool ?? true) {
                        return //do not show the dialogs
                    }
                    if showcaseStep == .tapEither && showcaseStep.highlights(zmanEntry.type) {
                        finishShowcase() // the explanation opens below: the walkthrough is done
                    }
                    if zmanEntry.type == .misheyakir60Zman && !zmanimList.contains(where: { $0.type == .misheyakir66Zman }) {
                        withAnimation {
                            updateZmanimList(add66Misheyakir: true)
                        }
                        if showcaseStep == .tapTalit { // the second opinion was added: highlight both rows
                            DispatchQueue.main.asyncAfter(deadline: .now() + ZmanimShowcase.waitForSecondRow) {
                                withAnimation { showcaseStep = .tapEither }
                            }
                        }
                    } else if zmanEntry.type == .alotHashacharZman && jewishCalendar.isRegularTaanis() && !jewishCalendar.isTishaBav() {
                        zmanInfoRequest = ZmanInfoRequest(type: zmanEntry.type, title: zmanEntry.title, zman: zmanEntry.zman, alternateType: .fastStartsNonTishaBavZman)
                    } else if zmanEntry.type == .sunsetZman && jewishCalendar.tomorrow().isTishaBav() {
                        zmanInfoRequest = ZmanInfoRequest(type: zmanEntry.type, title: zmanEntry.title, zman: zmanEntry.zman, alternateType: .fastStartsTishaBavZman)
                    } else if !ZmanimAlertInfoHolder(type: zmanEntry.type).getFullTitle().isEmpty {
                        zmanInfoRequest = ZmanInfoRequest(type: zmanEntry.type, title: zmanEntry.title, zman: zmanEntry.zman, alternateType: nil)
                    }
                } label: {
                    if zmanEntry.type.isZman {
                        zmanEntryRow(zmanEntry)
                    } else {
                        HStack {
                            Text("").frame(maxWidth: 0)
                            Spacer()
                            if zmanEntry.title.contains("\n") {
                                Text(zmanEntry.title)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.5)
                            } else {
                                Text(zmanEntry.title)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.5)
                            }
                            Spacer()
                        }
                    }
                }
                .id(zmanEntry.title)
                .background(ScrollViewFinder { autoScroller.scrollView = $0 })// lets Shabbat mode scroll the list
                .anchorPreference(key: ShowcaseRowsKey.self, value: .bounds) { showcaseStep.highlights(zmanEntry.type) ? [$0] : [] }
            }
            .listStyle(.plain)
            .overlayPreferenceValue(ShowcaseRowsKey.self) { anchors in
                GeometryReader { proxy in
                    if showcaseStep != .none, !anchors.isEmpty {
                        let rows = anchors.map { proxy[$0] }.reduce(CGRect.null) { $0.union($1) }
                        ShowcaseOverlay(hole: rows.insetBy(dx: -6, dy: -4), text: showcaseStep.text, onSkip: finishShowcase)
                    }
                }
            }
            .id(forceUpdate)
            .sheet(item: $zmanInfoRequest, onDismiss: runPendingZmanInfoAction) { request in
                ZmanEntryInfoView(
                    type: request.type,
                    alternateType: request.alternateType,
                    entryTitle: request.title,
                    zman: request.zman,
                    jewishMonth: request.jewishMonth,
                    candleLightingOffset: String(ZmanimFactory.candleLightingOffset(defaults: defaults)),
                    locationInfo: request.type == .location ? locationInfoMessage : "",
                    defaults: defaults
                ) { action in
                    pendingZmanInfoAction = action
                }
            }
            .refreshable {
                GlobalStruct.userChosenDate = Date()
                refreshTable()
            }
            .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .global).onEnded { value in
                let horizontalAmount = value.translation.width
                let verticalAmount = value.translation.height
                
                if abs(horizontalAmount) > abs(verticalAmount) {
                    if horizontalAmount < 0 {
                        updateDate(86400)
                    } else {
                        updateDate(-86400)
                    }
                }
            })
            .onChange(of: scrollToTop) { newValue in
                DispatchQueue.main.async {
                    scrollViewProxy.scrollTo(zmanimList.first?.title, anchor: .bottom)
                }
            }
            .onAppear {
                if shabbatMode {
                    autoScroller.start()
                }
            }
            .onDisappear {
                autoScroller.stop()
            }
            .onReceive(timerForShabbatMode) { _ in
                guard shabbatMode else { return }
                scheduleTimer()
                isFirstTimeForShabbatBanner = false
                GlobalStruct.userChosenDate = Date()
                refreshTable()
            }
        }
    }
    
    fileprivate func zmanEntryRow(_ zmanEntry: ZmanListEntry) -> some View {
        return HStack {
            if defaults.bool(forKey: "isZmanimInHebrew") && !Locale.isHebrewLocale() {
                Text(zmanEntry.zman == nil ? "XX:XX" : zmanEntry.zman!.format(defaults: defaults, timezone: timezone, secondTreatment: zmanEntry.secondTreatment))
                    .font(.system(size: zmanEntry.type == .misheyakir66Zman ? 18 : 20, weight: .regular))
                if zmanEntry.zman == nextUpcomingZman {
                    Image(systemName: "arrowtriangle.backward.fill")
                }
                Spacer()
                if zmanEntry.type == .misheyakir66Zman {
                    Text(zmanEntry.title)
                        .font(.system(size: 18, weight: .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                } else if zmanEntry.type == .plagHaminchaHBZman || zmanEntry.type == .plagHaminchaYYZman {
                    PelagZmanView(title: zmanEntry.title)
                } else if zmanEntry.type == .alotHashacharZman && jewishCalendar.isRegularTaanis() && !jewishCalendar.isTishaBav() {
                    VStack {
                        Text(zmanEntry.title)
                            .font(.system(size: 20, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Text(ZmanimTimeNames(defaults: defaults).getTaanitString().appending(ZmanimTimeNames(defaults: defaults).getStartsString()))
                            .font(.system(size: 18, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    }
                } else if zmanEntry.type == .sunsetZman && jewishCalendar.tomorrow().isTishaBav() {
                    VStack {
                        Text(zmanEntry.title)
                            .font(.system(size: 20, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Text(ZmanimTimeNames(defaults: defaults).getTaanitString().appending(ZmanimTimeNames(defaults: defaults).getStartsString()))
                            .font(.system(size: 18, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    }
                } else {
                    Text(zmanEntry.title)
                        .font(.system(size: 20, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
            } else {
                if zmanEntry.type == .misheyakir66Zman {
                    Text(zmanEntry.title)
                        .font(.system(size: 18, weight: .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                } else if zmanEntry.type == .plagHaminchaHBZman || zmanEntry.type == .plagHaminchaYYZman {
                        PelagZmanView(title: zmanEntry.title)
                } else if zmanEntry.type == .alotHashacharZman && jewishCalendar.isRegularTaanis() && !jewishCalendar.isTishaBav() {
                    VStack {
                        Text(zmanEntry.title)
                            .font(.system(size: 20, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Text(ZmanimTimeNames(defaults: defaults).getTaanitString().appending(ZmanimTimeNames(defaults: defaults).getStartsString()))
                            .font(.system(size: 18, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    }
                } else if zmanEntry.type == .sunsetZman && jewishCalendar.tomorrow().isTishaBav() {
                    VStack {
                        Text(zmanEntry.title)
                            .font(.system(size: 20, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Text(ZmanimTimeNames(defaults: defaults).getTaanitString().appending(ZmanimTimeNames(defaults: defaults).getStartsString()))
                            .font(.system(size: 18, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    }
                } else {
                    Text(zmanEntry.title)
                        .font(.system(size: 20, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
                Spacer()
                if zmanEntry.zman == nextUpcomingZman {
                    Image(systemName: "arrowtriangle.forward.fill")
                }
                Text(zmanEntry.zman == nil ? "XX:XX" : zmanEntry.zman!.format(defaults: defaults, timezone: timezone, secondTreatment: zmanEntry.secondTreatment))
                    .font(.system(size: zmanEntry.type == .misheyakir66Zman ? 18 : 20, weight: .regular))
            }
        }
        .foregroundStyle(zmanEntry.shouldBeDimmed ? .gray : (zmanEntry.type == .birkatHachmahZman ? .black : .primary))
        .background(
            zmanEntry.type == .birkatHachmahZman ?
            LinearGradient(
                gradient: Gradient(colors: [Color("Gold"), Color("GoldStart"), Color("Gold")]),
                startPoint: .leading,
                endPoint: .trailing
            )
            : .init(stops: [], startPoint: .leading, endPoint: .trailing)
        )
    }
    
    struct PelagZmanView: View {
        let title: String
        
        var body: some View {
            let (mainTitle, parenTitle) = splitTitle(title)
            
            HStack(spacing: 2) {
                Text(mainTitle)
                    .font(.system(size: 20, weight: .bold))
                    .lineLimit(1)
                    .layoutPriority(1) // prioritize full title
                
                if !parenTitle.isEmpty {
                    Text(parenTitle)
                        .font(.system(size: 20, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.4) // only shrink the parens
                        .layoutPriority(0) // lower priority so it shrinks first
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.layoutDirection, isHebrew(text: title) ? .rightToLeft : .leftToRight)
        }
        
        private func splitTitle(_ full: String) -> (String, String) {
            let pattern = #"^(.*?)\s*(\([^)]*\))?$"#
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: full, range: NSRange(full.startIndex..., in: full)) else {
                return (full, "")
            }
            
            let main = Range(match.range(at: 1), in: full).map { String(full[$0]) } ?? full
            let paren = Range(match.range(at: 2), in: full).map { String(full[$0]) } ?? ""
            
            return (main, paren)
        }
        
        private func isHebrew(text: String) -> Bool {
            return text.range(of: #"[\u0590-\u05FF]"#, options: .regularExpression) != nil
        }
    }

//    var scrollView: some View {
//        VStack {
//            ScrollViewReader { scrollViewProxy in
//                ScrollView {
//                    HStack {
//                        VStack(spacing: 10) {
//                            Color.clear.frame(height: 1).id("top") // this as a scroll anchor
//                            if Calendar.current.isDateInToday(userChosenDate) {
//                                Text(formatDate(format: "EEEE")).fontWeight(.heavy).foregroundStyle(Color.red)
//                            } else {
//                                Text(formatDate(format: "EEEE")).bold().foregroundStyle(Color.red)
//                            }
//                            Divider()
//                            HStack {
//                                VStack {
//                                    Text(formatDate(using: Calendar(identifier: .hebrew), format: "MMM")).bold()
//                                    Text(String(jewishCalendar.getJewishDayOfMonth())).font(.largeTitle)
//                                    Text(String(jewishCalendar.getJewishYear()))
//                                }
//                                .frame(maxWidth: .infinity, alignment: .center)
//                                
//                                Divider()
//                                
//                                VStack {
//                                    Text(formatDate(format: "MMM")).bold()
//                                    Text(String(Calendar.current.dateComponents([.day], from: GlobalStruct.userChosenDate).day ?? 1)).font(.largeTitle)
//                                    Text(String(Calendar.current.dateComponents([.year], from: GlobalStruct.userChosenDate).year ?? 1))
//                                }
//                                .frame(maxWidth: .infinity, alignment: .center)
//                            }
//                            .frame(maxWidth: .infinity)
//                        }
//                        .padding(.top, 0)
//                        .padding(.bottom, nil)
//                        .background(Color(.systemBackground))
//                        .frame(maxWidth: .infinity)
//                        .clipShape(RoundedRectangle(cornerRadius: 26))
//                        .onTapGesture {
//                            if datePickerIsVisible {
//                                withAnimation {
//                                    datePickerIsVisible.toggle()
//                                }
//                            }
//                            if hebrewDatePickerIsVisible {
//                                withAnimation {
//                                    hebrewDatePickerIsVisible.toggle()
//                                }
//                            }
//                        }
//                        
//                        VStack(alignment: .leading) {
//                            Text(locationName.isEmpty ? "Updating...".localized() : locationName).fontWeight(.heavy).padding(.bottom, 5)
//                                .onTapGesture {
//                                    showLocationInfoAlert = true
//                                }
//                            Text(jewishCalendar.getThisWeeksParasha()).fontWeight(.heavy).foregroundStyle(Color.gray)
//                            HStack(spacing: 5) {
//                                Image(systemName: "star")
//                                    .frame(width: 20).hidden()
//                                Text(jewishCalendar.getSpecialDay(addOmer: false))
//                                    .frame(maxWidth: .infinity, alignment: .leading)
//                            }
//                        }
//                        .frame(maxWidth: .infinity)
//                    }
//                    .frame(maxWidth: .infinity)
//                    .padding()
//                    
//                    VStack {
//                        if jewishCalendar.tomorrow().isAssurBemelacha() || jewishCalendar.isAssurBemelacha() {
//                            Text(getShabbatStartEndsAsString())
//                            Rectangle()
//                                .frame(height: 1)
//                                .foregroundColor(Color.secondary)
//                        }
//                        if !jewishCalendar.tomorrow().isYomKippur() || !jewishCalendar.isYomKippur() {
//                            if jewishCalendar.tomorrow().isTaanis() {
//                                Text(jewishCalendar.tomorrow().yomTovAsString())
//                                Text(getFastStartTime())
//                                Text(getFastEndTime())
//                                Rectangle()
//                                    .frame(height: 1)
//                                    .foregroundColor(Color.secondary)
//                            } else if jewishCalendar.isTaanis() {
//                                Text(jewishCalendar.yomTovAsString())
//                                Text(getFastStartTime())
//                                Text(getFastEndTime())
//                                Rectangle()
//                                    .frame(height: 1)
//                                    .foregroundColor(Color.secondary)
//                            }
//                        }
//                        if !jewishCalendar.getBirchatLevanaStatus().isEmpty {
//                            Text(jewishCalendar.getBirchatLevanaStatus())
//                            Text(getMoonRiseSet(isRise: true))
//                            Text(getMoonRiseSet(isRise: false))
//                            Rectangle()
//                                .frame(height: 1)
//                                .foregroundColor(Color.secondary)
//                        }
//                        if doesTekufaOccurToday() {
//                            Text(jewishCalendar.getTekufaName())
//                            Text("Do not drink ....")
//                            Rectangle()
//                                .frame(height: 1)
//                                .foregroundColor(Color.secondary)
//                        }
//                        Divider()
//                        ForEach(zmanimList, id: \.self) { zmanEntry in
//                            if zmanEntry.isZman {
//                                zmanEntryRow(zmanEntry)
//                                    .padding(.leading).padding(.trailing)
//                                    .onTapGesture {
//                                        if shabbatMode || !defaults.bool(forKey: "showZmanDialogs") {
//                                            return//do not show the dialogs
//                                        }
//                                        if zmanEntry.title == ZmanimTimeNames(defaults: defaults).getTalitTefilinString() && !zmanimList.contains(where: { $0.is66MisheyakirZman == true }) {
//                                            withAnimation {
//                                                updateZmanimList(add66Misheyakir: true)
//                                            }
//                                        } else {
//                                            selectedZman = zmanEntry
//                                            showZmanAlert = true
//                                        }
//                                    }
//                                    .confirmationDialog(ZmanimAlertInfoHolder(type: zmanEntry.type).getFullTitle(), isPresented: $showZmanAlert, titleVisibility: .visible) {
//                                        if selectedZman.title.contains(ZmanimTimeNames(defaults: defaults).getHaNetzString()) {
//                                            Button("Setup Visible Sunrise") {
//                                                nextView = .setupVisibleSunrise
//                                                showNextView = true
//                                            }
//                                        }
//                                        if selectedZman.title.contains("Birkat Halevana") || selectedZman.title.contains("ברכת הלבנה") {
//                                            Button("Show Full Text") {
//                                                GlobalStruct.chosenPrayer = "Birchat Halevana"
//                                                nextView = .siddur
//                                                showNextView = true
//                                            }
//                                        }
//                                        if selectedZman.title.contains("day of Omer") || selectedZman.title.contains("ימים לעומר") {
//                                            Button("Show Full Text") {
//                                                GlobalStruct.chosenPrayer = "Sefirat HaOmer"
//                                                nextView = .siddur
//                                                showNextView = true
//                                            }
//                                        }
//                                        if #available(iOS 16.2, *), ActivityAuthorizationInfo().areActivitiesEnabled {
//                                            if selectedZman.isZman
//                                                && (selectedZman.zman?.timeIntervalSince1970 ?? Date().timeIntervalSince1970 > Date().timeIntervalSince1970) //after now
//                                                && selectedZman.zman?.timeIntervalSinceNow ?? Date().timeIntervalSinceNow < 28800 {// not after 8 hours
//                                                Button("Keep track of this zman with a Live Activity?") {
//                                                    let attributes = Rabbi_Ovadiah_Yosef_Calendar_WidgetAttributes(zmanName: selectedZman.title)
//                                                    let contentState = Rabbi_Ovadiah_Yosef_Calendar_WidgetAttributes.TimerStatus(endTime: selectedZman.zman ?? Date())
//                                                    _ = try? Activity<Rabbi_Ovadiah_Yosef_Calendar_WidgetAttributes>.request(attributes: attributes, content: ActivityContent.init(state: contentState, staleDate: nil), pushType: nil)
//                                                }
//                                            }
//                                        }
//                                        Button("Dismiss", role: .cancel) { }
//                                    } message: {
//                                        Text(ZmanimAlertInfoHolder(type: zmanEntry.type).getFullMessage().replacingOccurrences(of: "%c", with: String(zmanimCalendar.candleLightingOffset)))
//                                    }.textCase(nil)
//                                Divider()
//                            }
//                        }
//                        Text(jewishCalendar.getTachanun())
//                        Text(jewishCalendar.getIsUlChaparatPeshaSaid())
//                        Text(jewishCalendar.getIsMashivHaruchOrMoridHatalSaid()).padding()
//                    }
//                    .frame(maxWidth: .infinity, maxHeight: .infinity) // Takes up all remaining space
//                    .background(Color(.systemBackground))
//                }
//                .background(Color(uiColor: .systemGray6))
//                .offset(y: scrollViewOffset)
//                .refreshable {
//                    refreshTable()
//                }
//                .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .global).onEnded { value in
//                    let horizontalAmount = value.translation.width
//                    let verticalAmount = value.translation.height
//                    
//                    if abs(horizontalAmount) > abs(verticalAmount) {
//                        if horizontalAmount < 0 {
//                            updateDate(86400)
//                        } else {
//                            updateDate(-86400)
//                        }
//                    }
//                })
//                .onChange(of: scrollToTop) { newValue in
//                    DispatchQueue.main.async {
//                        scrollViewProxy.scrollTo("top", anchor: .bottom)// use the anchor
//                    }
//                }
//                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) // Keep it compact
//            }
//        }
//    }
    
    /// The royzmanim.com link for the current location. URLComponents escapes the location name, which can contain
    /// spaces, commas, parentheses or "&" (building the string by hand gave no URL at all on iOS 15 and 16).
    func shareURL() -> URL? {
        var components = URLComponents(string: "https://royzmanim.com/calendar")
        components?.queryItems = [
            URLQueryItem(name: "locationName", value: locationName),
            URLQueryItem(name: "lat", value: String(lat)),
            URLQueryItem(name: "long", value: String(long)),
            URLQueryItem(name: "elevation", value: String(elevation)),
            URLQueryItem(name: "timeZone", value: timezone.identifier),
        ]
        // "+" is left as is, but websites read it as a space (e.g. in "Etc/GMT+2"), so escape it too.
        let query = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components?.percentEncodedQuery = query
        return components?.url
    }

    /// Same as the Android app: fully refresh (location, today's date, notifications) only if the user was away for
    /// more than two hours or the day changed. Otherwise just redraw the list.
    func refreshIfUserWasAway() {
        if GlobalStruct.resetChosenDateIfUserWasAway() {
            refreshTable()
        } else {
            userChosenDate = GlobalStruct.userChosenDate
            syncCalendarDates()
            updateZmanimList()
        }
    }

    fileprivate func updateDate(_ seconds: TimeInterval) {
        userChosenDate = userChosenDate.advanced(by: seconds)
        GlobalStruct.userChosenDate = userChosenDate
        syncCalendarDates()
        updateZmanimList()
        scrollToTop.toggle()
    }
    
    var body: some View {
        if shabbatMode && !isBannerHidden {
            MarqueeText(
                text: getShabbatBannerText(isFirstTime: isFirstTimeForShabbatBanner) + getShabbatBannerText(isFirstTime: isFirstTimeForShabbatBanner) + getShabbatBannerText(isFirstTime: isFirstTimeForShabbatBanner),
                font: UIFont.systemFont(ofSize: UIFont.buttonFontSize, weight: .bold),
                leftFade: 0,
                rightFade: 0,
                startDelay: 0,
                foregroundColor: getShabbatBannerColors(isFirstTime: isFirstTimeForShabbatBanner, textOnly: true),
                backgroundColor: getShabbatBannerColors(isFirstTime: isFirstTimeForShabbatBanner, textOnly: false)
            )
            .onTapGesture {
                isBannerHidden = true
            }
        }
        if #available(iOS 17.0, *) {
            if useWeeklyView {
                alerts(view: weeklyView)
                    .overlay { placeholderWhileLocating }
            } else if useSimpleList {
                alerts(view: simpleListView)
                    .overlay { placeholderWhileLocating }
                    .scrollDisabled(shabbatMode)
            } else {
                //alerts(view: scrollView)
                    //.scrollDisabled(shabbatMode)
            }
        } else {// The ScrollView should work on iOS 16 and below, but SwiftUI on those iOS verisons does not like the turnary above
            if #available(iOS 16.0, *) {
                alerts(view: simpleListView)
                    .overlay { placeholderWhileLocating }
                    .scrollDisabled(shabbatMode)
            } else {
                alerts(view: simpleListView)
                    .overlay { placeholderWhileLocating }
            }
        }
        HStack {
            Button {
                updateDate(useWeeklyView ? -86400 * 7 : -86400)
            } label: {
                Image(systemName: "arrowtriangle.backward.fill").resizable().scaledToFit().frame(width: 18, height: 18)
            }
            .padding(.leading, 2)
            Spacer()
            Button {
                withAnimation(.easeInOut) {
                    datePickerIsVisible.toggle()
                }
            } label: {
                Image(systemName: "calendar").resizable().scaledToFit().frame(width: 26, height: 26)
            }
            Spacer()
            Button {
                updateDate(useWeeklyView ? 86400 * 7 : 86400)
            } label: {
                Image(systemName: "arrowtriangle.forward.fill").resizable().scaledToFit().frame(width: 18, height: 18)
            }
            .padding(.trailing, 2)
        }
        .disabled(shabbatMode)
        .padding(.init(top: 2, leading: 0, bottom: 8, trailing: 0))
        .sheet(isPresented: $showShareSheet) {
            let image = UIImage(named: "AppIcon")
            let textToShare = "Find all the Zemanim on Zemaneh Yosef".localized()
            
            if let myWebsite = shareURL() {
                ShareSheet(items: [textToShare, myWebsite, image ?? UIImage(systemName: "square.and.arrow.up") as Any])
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ZmanimMenu()
                    .environment(\.isEnabled, true)
            }
        }
        .onAppear { startShowcaseIfNeeded() }
        .onReceive(TabRouter.shared.$requestedPage) { page in
            guard let page, page.tab == TabRouter.zmanim else { return }
            DispatchQueue.main.async { open(page) }
        }
        .onChange(of: isWaitingForPlace) { isWaiting in
            if !isWaiting { TabRouter.shared.zmanimAreShown() }
        }
        .onChange(of: zmanimList) { _ in startShowcaseIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: ROYZmanim.storedDataDidLoad)) { _ in
            zmanimDataDidLoad() // drawn with standard air until the stored data were read: draw it with them
        }
        .onReceive(NotificationCenter.default.publisher(for: ROYZmanimProvider.horizonDidComplete)) { _ in
            loadZmanimData() // the days past the forecast have a visible sunrise now, from the data in memory
        }
        .onReceive(NotificationCenter.default.publisher(for: ROYZmanimContext.deferredTracesDidFinish)) { _ in
            zmanimDataDidLoad(computedVisibleSunrise: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: OwnBases.didArrive)) { _ in
            // the base level of this very place arrived after the times were shown (a new elevation, or the server was still
            // building it): the elevated times move with it, here, on the widgets, the notifications and the watch
            recreateZmanimCalendar(loadData: false)
            syncCalendarDates()
            setNextUpcomingZman()
            updateZmanimList()
            WidgetCenter.shared.reloadAllTimelines()
            NotificationManager.instance.initializeLocationObjectsAndSetNotifications()
            sessionManager.sendSettings(locationName: locationName)
        }
        .onReceive(NotificationCenter.default.publisher(for: ROYZmanim.statusDidChange)) { _ in
            refreshDataStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: ROYZmanim.dataSettingsDidChange)) { _ in
            // a weather / terrain / haze switch or the elevation setting changed in Settings
            recreateZmanimCalendar()
            setNextUpcomingZman()
            updateZmanimList()
        }
        .onReceive(NotificationCenter.default.publisher(for: ServerReachability.didChange).receive(on: DispatchQueue.main)) { _ in
            // the elevation setting's default follows whether the refraction server can be reached
            let before = defaults.bool(forKey: ElevationSetting.effectiveKey)
            guard defaults.applyUseElevationDefault() != before else { return }
            useElevation = !before
            GlobalStruct.useElevation = useElevation
            resolveElevation()
            ROYZmanim.dataSettingsChanged() // recomputes here and on the Netz countdown
            WidgetCenter.shared.reloadAllTimelines()
            NotificationManager.instance.initializeLocationObjectsAndSetNotifications()
            sessionManager.sendSettings(locationName: locationName)
        }
        .onReceive(NotificationCenter.default.publisher(for: GroundElevation.didChange)) { notification in
            // the server's height replaced AWS's stand-in after the times were shown: they move with it, here, on the Netz
            // countdown, the widgets, the notifications and the watch
            guard notification.object as? String == locationName, defaults.bool(forKey: "useElevation") else { return }
            elevation = defaults.double(forKey: "elevation" + locationName)
            ROYZmanim.dataSettingsChanged()
            WidgetCenter.shared.reloadAllTimelines()
            NotificationManager.instance.initializeLocationObjectsAndSetNotifications()
            sessionManager.sendSettings(locationName: locationName)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("elevation"))) { notification in
            if let value = notification.object as? String,
               let doubleValue = Double(value) {
                elevation = doubleValue
                defaults.set(elevation, forKey: "elevation" + locationName)
                recreateZmanimCalendar()
                setNextUpcomingZman()
                updateZmanimList()
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = defaults.bool(forKey: "keepMainScreenOn") || shabbatMode
            if !defaults.bool(forKey: "isSetup") {
                defaults.set(true, forKey: "showZmanDialogs")
                setNotificationsDefaults()
            }
            if !defaults.bool(forKey: "massUpdateCheck") {// since version 6.4, we need to move everyone to AH mode if they are outside of Israel. This should eventually be removed, but far into the future
                if !defaults.bool(forKey: "inIsrael") {
                    defaults.set(true, forKey: "LuachAmudeiHoraah")
                    defaults.set(false, forKey: "useElevation")
                }
                defaults.set(true, forKey: "massUpdateCheck")// do not check again
            }
            defaults.removeChaiTablesLeftovers() // visible sunrise no longer comes from downloaded ChaiTables
            defaults.removeRetiredElevationKeys() // the old elevation and terrain switches are reset (Android 66a82ca); after massUpdateCheck
            GlobalStruct.useElevation = defaults.bool(forKey: "useElevation")
            useElevation = GlobalStruct.useElevation
            if !Self.updateChecked {// once each time the app runs, not every time this tab is opened
                Self.updateChecked = true
                CheckUpdate.shared.showUpdate(withConfirmation: true, isForSwiftUI: true) { needsUpdate, appURL in
                    if appURL == nil { Self.updateChecked = false }// no answer (offline): check again next time
                    appStoreURL = appURL
                    showAppUpdateAlert = needsUpdate
                }
            }
            syncOldDefaults()
            userChosenDate = GlobalStruct.userChosenDate
            syncCalendarDates()
            //simpleList = defaults.bool(forKey: "useSimpleList")
            useSimpleList = true// temp
            useWeeklyView = defaults.bool(forKey: "useWeeklyView")
            if useWeeklyView {
                userChosenDate = startOfWeekSunday(for: userChosenDate)
                syncCalendarDates()
            }
            if !defaults.bool(forKey: "isSetup") {
                nextView = .setup
                showNextView = true
            } else { //not first run
                if defaults.bool(forKey: "useAdvanced") {
                    setLocation(defaultsLN: "advancedLN", defaultsLat: "advancedLat", defaultsLong: "advancedLong", defaultsTimezone: "advancedTimezone")
                } else if defaults.bool(forKey: "useLocation1") {
                    setLocation(defaultsLN: "location1", defaultsLat: "location1Lat", defaultsLong: "location1Long", defaultsTimezone: "location1Timezone")
                } else if defaults.bool(forKey: "useLocation2") {
                    setLocation(defaultsLN: "location2", defaultsLat: "location2Lat", defaultsLong: "location2Long", defaultsTimezone: "location2Timezone")
                } else if defaults.bool(forKey: "useLocation3") {
                    setLocation(defaultsLN: "location3", defaultsLat: "location3Lat", defaultsLong: "location3Long", defaultsTimezone: "location3Timezone")
                } else if defaults.bool(forKey: "useLocation4") {
                    setLocation(defaultsLN: "location4", defaultsLat: "location4Lat", defaultsLong: "location4Long", defaultsTimezone: "location4Timezone")
                } else if defaults.bool(forKey: "useLocation5") {
                    setLocation(defaultsLN: "location5", defaultsLat: "location5Lat", defaultsLong: "location5Long", defaultsTimezone: "location5Timezone")
                } else if defaults.bool(forKey: "useZipcode") {
                    setLocation(defaultsLN: "locationName", defaultsLat: "lat", defaultsLong: "long", defaultsTimezone: "timezone")
                } else {
                    DispatchQueue.global().async {
                        if CLLocationManager.locationServicesEnabled() {
                            let locationManager = CLLocationManager()
                            switch locationManager.authorizationStatus {
                            case .restricted, .denied:
                                DispatchQueue.main.async {
                                    showLocationServicesDisabledAlert = true
                                }
                                print("No access")
                                break
                            case .authorizedAlways, .authorizedWhenInUse:
                                //self.getUserLocation() this does not work for some reason. I assume it is because it works on another thread
                                break
                            case .notDetermined:
                                break
                            @unknown default:
                                break
                            }
                        } else {
                            showLocationServicesDisabledAlert = true
                            print("No access")
                        }
                    }
                    getUserLocation()
                }
                // another swiftUI hack because they removed onViewDidAppear, I'm concerned about what will happen if it takes too long to get the location...
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    refreshTable()
                }
                userChosenDate = GlobalStruct.userChosenDate
                syncCalendarDates()
            }
            defaults.set(locationName, forKey: "lastKnownLocation")
            checkIfUserIsInIsrael()
            createBackgroundThreadForNextUpcomingZman()
            refreshIfUserWasAway()
        }
        .onDisappear {
            timerForNextZman?.invalidate()
        }
        .onChange(of: zmanimList) { _ in publishDailySummary() }
        .onChange(of: locationName) { _ in publishDailySummary() }
        .onChange(of: dataStatus) { _ in publishDailySummary() }
        .onReceive(NotificationCenter.default.publisher(for: ROYZmanim.refreshDue)) { _ in
            loadZmanimData() // the place's data are due for a newer forecast (redraws only what changed)
        }
        .onChange(of: scenePhase) { newPhase in
            switch newPhase {
            case .active:
                if defaults.bool(forKey: "sharedPlacePending") { // a place shared into the app (the Share Extension) is the location now
                    defaults.removeObject(forKey: "sharedPlacePending")
                    refreshTable()
                }
                refreshIfUserWasAway() // coming back to the app, like Android's onResume
                loadZmanimData() // newer weather may be out (nothing happens while the data in memory is current)
                if #available(iOS 16.2, *) {
                    ZmanEntryInfoView.endPassedLiveActivities()
                }
            case .background:
                GlobalStruct.lastTimeUserWasInApp = Date()
            default:
                break
            }
        }
        .background {
            NavigationLink("", isActive: $showNextView) {
                switch nextView {
                case .netz:
                    NetzView().applyToolbarHidden()
                case .horizon:
                    HorizonView(date: userChosenDate).applyToolbarHidden()
                case .molad:
                    MoladView().applyToolbarHidden()
                case .jerDirection:
                    JerDirectionView().applyToolbarHidden()
                case .setup:
                    WelcomeScreenView()
                        .navigationBarBackButtonHidden(!defaults.bool(forKey: "isSetup"))
                        .applyToolbarHidden()
                case .setupElevation:
                    SetupElevationView(locationName: locationName).applyToolbarHidden()
                case .searchForPlace:
                    GetUserLocationView().applyToolbarHidden()
                case .settings:
                    SettingsView().applyToolbarHidden()
                case .siddur:
                    UIKitSiddurControllerView().applyToolbarHidden() // Temp
                default:
                    EmptyView()
                }
            }.hidden()
            .coversDailySummary("2:zmanim", showNextView)// the iPad sidebar slides away
        }
    }
}

// MARK: - View Modifier for Hiding Toolbar
extension View {
    @ViewBuilder
    func applyToolbarHidden() -> some View {
        if #available(iOS 18.0, *) {
            self.toolbarVisibility(.hidden, for: .tabBar)
        } else if #available(iOS 16.0, *) {
            self.toolbar(.hidden, for: .tabBar)
        } else {
            self // TODO
        }
    }
}

public enum NextView {
    case netz
    case horizon
    case molad
    case jerDirection
    case setup
    case setupElevation
    case searchForPlace
    case settings
    case siddur
    case none
}

/// Slowly scrolls the zmanim list up and down while Shabbat/Chag mode is on.
/// It moves the list's UIKit scroll view once per screen refresh, so it only does work while running and stays smooth on 60Hz and 120Hz screens.
final class ShabbatAutoScroller: NSObject {
    /// How fast the list moves, in points per second.
    static let pointsPerSecond: CGFloat = 90
    /// How long to rest at the top and bottom before turning around, in seconds.
    static let pauseAtEnds: CFTimeInterval = 2

    weak var scrollView: UIScrollView?
    private var displayLink: CADisplayLink?
    private var direction: CGFloat = 1 // 1 = down, -1 = up
    private var pausedUntil: CFTimeInterval = 0

    var isRunning: Bool { displayLink != nil }

    func start() {
        guard displayLink == nil else { return }
        direction = 1
        pausedUntil = 0
        let link = CADisplayLink(target: WeakTarget(self), selector: #selector(WeakTarget.step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    fileprivate func step(_ link: CADisplayLink) {
        guard let scrollView, scrollView.window != nil else { return }
        guard link.timestamp >= pausedUntil else { return }

        let topY = -scrollView.adjustedContentInset.top
        let bottomY = max(topY, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
        guard bottomY > topY else { return } // everything already fits on screen

        let elapsed = min(link.targetTimestamp - link.timestamp, 0.1)
        var y = scrollView.contentOffset.y + direction * Self.pointsPerSecond * CGFloat(elapsed)
        if y >= bottomY {
            y = bottomY
            direction = -1
            pausedUntil = link.timestamp + Self.pauseAtEnds
        } else if y <= topY {
            y = topY
            direction = 1
            pausedUntil = link.timestamp + Self.pauseAtEnds
        }
        scrollView.contentOffset = CGPoint(x: scrollView.contentOffset.x, y: y)
    }

    deinit {
        displayLink?.invalidate()
    }

    /// CADisplayLink keeps a strong reference to its target, so it points at this small object instead of the scroller.
    private final class WeakTarget: NSObject {
        weak var owner: ShabbatAutoScroller?
        init(_ owner: ShabbatAutoScroller) { self.owner = owner }
        @objc func step(_ link: CADisplayLink) {
            if let owner { owner.step(link) } else { link.invalidate() }
        }
    }
}

/// Finds the UIKit scroll view that a SwiftUI List is built on, by walking up from a view placed inside one of its rows.
struct ScrollViewFinder: UIViewRepresentable {
    let onFound: (UIScrollView) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        DispatchQueue.main.async {
            var current = uiView.superview
            while let view = current {
                if let scrollView = view as? UIScrollView {
                    onFound(scrollView)
                    return
                }
                current = view.superview
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    
    func makeUIViewController(context: Context) -> UIActivityViewController {
        return UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

#Preview {
    ZmanimView()
}
