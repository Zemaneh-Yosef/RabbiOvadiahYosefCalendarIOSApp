//
//  ContentView.swift
//  Rabbi Ovadiah Yosef Calendar watchOS Watch App
//
//  Created by User on 11/16/23.
//

import Foundation
import SwiftUI
import KosherSwift
import ROYZmanimKit
import SunCalc
import CoreLocation
import WidgetKit

let defaults = UserDefaults.standard // user defaults do not get brought over from the main iOS app, so no suiteID will help
var timezone: TimeZone = TimeZone.current.corrected()
var userChosenDate: Date = Date()
var nextUpcomingZman: ZmanListEntry? = nil
var zmanimCalendar = ROYZmanimCalendar(geoLocation: GeoLocation())
var jewishCalendar: JewishCalendar = JewishCalendar()

/// Reports where the next zman's row is on screen, so the full-screen view can shrink into it.
private struct UpcomingRowFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

struct ContentView: View {
    @State private var zmanimList: [ZmanListEntry] = []
    @StateObject private var settings = InterfaceController()
    @Environment(\.scenePhase) private var scenePhase

    /// Like the Wear OS app: the next zman first fills the screen, and the first scroll, crown turn or tap shrinks it into its row in the list.
    @State private var showFullScreenZman = false
    @State private var fullScreenCollapsing = false
    @State private var upcomingRowFrame: CGRect = .zero
    @State private var crownValue = 0.0
    @FocusState private var fullScreenFocused: Bool
    @State private var lastTimeUserWasInApp = Date()
    @State private var nextZmanTimer: Timer?

    /// The background of the next zman, both full screen and as a row (like the dark gray chip on Wear OS).
    private let highlightColor = Color(white: 0.22)
    /// How long the full-screen view takes to shrink into its row.
    private let collapseDuration = 0.4

    var body: some View {
        ZStack {
            NavigationStack {
                ScrollViewReader { proxy in
                    List {
                        ForEach(zmanimList, id: \.title) { zmanTime in
                            row(for: zmanTime)
                                .id(zmanTime.zman?.timeIntervalSince1970)
                                .listRowBackground(isUpcoming(zmanTime) ? rowHighlight : nil)
                        }
                    }
                    .onChange(of: zmanimList, {
                        proxy.scrollTo(nextUpcomingZman?.zman?.timeIntervalSince1970, anchor: .center)
                    })
                    .overlay {
                        if zmanimList.isEmpty {
                            // Only when there is no location yet (first launch with no GPS fix): say so instead of showing a blank screen.
                            VStack(spacing: 8) {
                                ProgressView()
                                Text("Getting your location…")
                                    .multilineTextAlignment(.center)
                                Text("Make sure location access is on for this app.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .padding()
                        }
                    }
                }
                .navigationTitle(settings.description)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button(action: { changeDay(by: -1) }) {
                            Image(systemName: "chevron.left")
                        }
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button(action: { changeDay(by: 1) }) {
                            Image(systemName: "chevron.right")
                        }
                    }
                }
            }
            .onPreferenceChange(UpcomingRowFrameKey.self) { upcomingRowFrame = $0 }

            if showFullScreenZman, let upcoming = nextUpcomingZman {
                fullScreenZman(upcoming)
            }
        }
        .onChange(of: settings.hash, {
            getZmanimCalendarWithLocation { complexZmanimCalendar in
                zmanimCalendar = complexZmanimCalendar // ROYZmanim's; ZmanimFactory shows the phone's synced times where it has them
                timezone = complexZmanimCalendar.geoLocation.timeZone
                jewishCalendar = JewishCalendar(workingDate: jewishCalendar.workingDate, timezone: timezone, inIsrael: defaults.bool(forKey: "inIsrael"), useModernHolidays: true)
                setNextUpcomingZman()
                zmanimList = updateZmanimList()
                scheduleNextZmanTimer()
            }
        })
        .onAppear {
            loadToday()
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                // Same as Wear OS: after more than two minutes away, go back to today and show the next zman full screen again.
                if Date().timeIntervalSince(lastTimeUserWasInApp) > 120 {
                    loadToday()
                }
            case .background, .inactive:
                lastTimeUserWasInApp = Date()
            @unknown default:
                break
            }
        }
    }

    // MARK: - Rows

    private func isUpcoming(_ entry: ZmanListEntry) -> Bool {
        entry.type.isZman && entry.zman != nil && entry.zman == nextUpcomingZman?.zman
    }

    /// The gray background of the next zman's row. It also measures the row, so the full-screen view knows where to shrink to.
    private var rowHighlight: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(highlightColor)
            .background(GeometryReader { geometry in
                Color.clear.preference(key: UpcomingRowFrameKey.self, value: geometry.frame(in: .global))
            })
    }

    @ViewBuilder
    private func row(for zmanTime: ZmanListEntry) -> some View {
        HStack {
            if !zmanTime.type.isZman {
                Spacer()
                Text(zmanTime.title)
                    .multilineTextAlignment(.center)
                Spacer()
            } else if let zman = zmanTime.zman {
                zmanRowContent(title: zmanTime.title, time: formatted(zman, zmanTime), upcoming: isUpcoming(zmanTime))
            }
        }
    }

    private func formatted(_ zman: Date, _ entry: ZmanListEntry) -> String {
        zman.format(defaults: defaults, timezone: timezone, secondTreatment: entry.secondTreatment)
    }

    /// Title and time in one row, in the order the user chose (time first for Hebrew).
    @ViewBuilder
    private func zmanRowContent(title: String, time: String, upcoming: Bool) -> some View {
        let titleText = Text(title).fontWeight(upcoming ? .bold : .regular)
        let timeText = Text(time).fontWeight(upcoming ? .bold : .regular)
        if defaults.bool(forKey: "isZmanimInHebrew") {
            timeText
            Spacer()
            titleText
        } else {
            titleText
            Spacer()
            timeText
        }
    }

    // MARK: - Full-screen next zman

    private func fullScreenZman(_ upcoming: ZmanListEntry) -> some View {
        GeometryReader { screen in
            let fullScreen = screen.frame(in: .global)
            // Shrink into the row if we know where it is. Otherwise (e.g. the next zman is tomorrow's) shrink toward the middle and fade.
            let rowKnown = upcomingRowFrame != .zero
            let target = fullScreenCollapsing
                ? (rowKnown ? upcomingRowFrame : CGRect(x: fullScreen.midX - 40, y: fullScreen.midY - 20, width: 80, height: 40))
                : fullScreen
            let time = upcoming.zman.map { formatted($0, upcoming) } ?? "XX:XX"

            ZStack {
                RoundedRectangle(cornerRadius: fullScreenCollapsing ? 12 : 40)
                    .fill(highlightColor)

                // Full-screen layout: fades out as it shrinks.
                VStack(spacing: 6) {
                    Text(upcoming.title)
                        .font(.title3)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .minimumScaleFactor(0.6)
                    Text(time)
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                .opacity(fullScreenCollapsing ? 0 : 1)

                // Row layout: fades in, so the shape lands looking like the row under it.
                HStack {
                    zmanRowContent(title: upcoming.title, time: time, upcoming: true)
                }
                .padding(.horizontal, 10)
                .opacity(fullScreenCollapsing ? 1 : 0)
            }
            .frame(width: target.width, height: target.height)
            .position(x: target.midX - fullScreen.minX, y: target.midY - fullScreen.minY)
            .opacity(fullScreenCollapsing && !rowKnown ? 0 : 1)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { collapseFullScreenZman() }
        .gesture(DragGesture(minimumDistance: 4).onChanged { _ in collapseFullScreenZman() })
        .focusable()
        .focused($fullScreenFocused)
        .digitalCrownRotation($crownValue)
        .onChange(of: crownValue) { collapseFullScreenZman() }
        .onAppear { fullScreenFocused = true }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text("Shows all zmanim"))
    }

    private func collapseFullScreenZman() {
        guard showFullScreenZman, !fullScreenCollapsing else { return }
        withAnimation(.easeInOut(duration: collapseDuration)) {
            fullScreenCollapsing = true
        } completion: {
            showFullScreenZman = false
            fullScreenCollapsing = false
        }
    }

    private func presentFullScreenZman() {
        guard nextUpcomingZman?.zman != nil else { return }
        fullScreenCollapsing = false
        showFullScreenZman = true
    }

    // MARK: - Data

    /// Loads today's zmanim and shows the next one full screen.
    private func loadToday() {
        var isFirstAnswer = true
        getZmanimCalendarWithLocation { complexZmanimCalendar in
            // Once the complex zmanim calendar is obtained,
            // update the zmanimList using the data obtained with the current date
            zmanimCalendar = complexZmanimCalendar // ROYZmanim's; ZmanimFactory shows the phone's synced times where it has them
            timezone = complexZmanimCalendar.geoLocation.timeZone
            jewishCalendar = JewishCalendar(workingDate: jewishCalendar.workingDate, timezone: timezone, inIsrael: defaults.bool(forKey: "inIsrael"), useModernHolidays: true)
            if isFirstAnswer {
                userChosenDate = Date()
            }
            syncCalendarDates()
            setNextUpcomingZman()
            zmanimList = updateZmanimList()
            if isFirstAnswer {
                presentFullScreenZman()
            }
            isFirstAnswer = false
            scheduleNextZmanTimer()
            lastTimeUserWasInApp = Date()
        }
    }

    /// When the next zman passes, move on to the one after it and show it full screen again (like Wear OS).
    private func scheduleNextZmanTimer() {
        nextZmanTimer?.invalidate()
        // If there is no upcoming zman (e.g. polar day/night), check again in an hour.
        let seconds = nextUpcomingZman?.zman.map { max(0, $0.timeIntervalSinceNow) } ?? 3600
        nextZmanTimer = Timer.scheduledTimer(withTimeInterval: seconds + 1, repeats: false) { _ in
            DispatchQueue.main.async {
                setNextUpcomingZman()
                zmanimList = updateZmanimList()
                if Calendar.current.isDateInToday(userChosenDate) {
                    presentFullScreenZman()
                }
                scheduleNextZmanTimer()
            }
        }
    }

    func changeDay(by amount: Int) {
        userChosenDate = Calendar.current.date(byAdding: .day, value: amount, to: userChosenDate) ?? Date()
        syncCalendarDates()
        zmanimList = updateZmanimList()
    }
}

func updateZmanimList() -> Array<ZmanListEntry> {
    var zmanimList = Array<ZmanListEntry>()
    if !defaults.bool(forKey: "hasGottenDataFromApp") {
        zmanimList.append(ZmanListEntry(title: "Settings not recieved from the Main App. Please open up the app on your phone.".localized()))
    }
    let dateFormatter = DateFormatter()
    dateFormatter.dateFormat = "d MMMM, yyyy"
    dateFormatter.timeZone = timezone
    zmanimList.append(ZmanListEntry(title: zmanimCalendar.geoLocation.locationName))
    var date = dateFormatter.string(from: userChosenDate)
            
    let hDateFormatter = DateFormatter()
    hDateFormatter.calendar = Calendar(identifier: .hebrew)
    hDateFormatter.dateFormat = "d MMMM, yyyy"
    var hebrewDate = hDateFormatter.string(from: userChosenDate)
        .replacingOccurrences(of: "Heshvan", with: "Cheshvan")
        .replacingOccurrences(of: "Tamuz", with: "Tammuz")
    
    if Locale.isHebrewLocale() {
        let hebrewDateFormatter = HebrewDateFormatter()
        hebrewDateFormatter.hebrewFormat = true
        hebrewDate = hebrewDateFormatter.format(jewishCalendar: jewishCalendar)
    }
    
    if Calendar.current.isDateInToday(userChosenDate) {
        if Date() > zmanimCalendar.getSunset() ?? Date() {
            hebrewDate = hDateFormatter.string(from: userChosenDate.addingTimeInterval(86400))
                .replacingOccurrences(of: "Heshvan", with: "Cheshvan")
                .replacingOccurrences(of: "Tamuz", with: "Tammuz")
            
            if Locale.isHebrewLocale() {
                let hebrewDateFormatter = HebrewDateFormatter()
                hebrewDateFormatter.hebrewFormat = true
                hebrewDate = hebrewDateFormatter.format(jewishCalendar: jewishCalendar.tomorrow())
            }
            date += "\n🌙\n" + hebrewDate
        } else {
            date += "\n☀️\n" + hebrewDate
        }
    } else {
        date += "\n" + hebrewDate
    }
    zmanimList.append(ZmanListEntry(title:date))
    //forward jewish calendar to saturday
    while jewishCalendar.getDayOfWeek() != 7 {
        jewishCalendar.forward()
    }
    let hebrewDateFormatter = HebrewDateFormatter()
    hebrewDateFormatter.hebrewFormat = true
    //now that we are on saturday, check the parasha
    let specialParasha = hebrewDateFormatter.formatSpecialParshah(jewishCalendar: jewishCalendar)
    var parasha = hebrewDateFormatter.formatParshah(parsha: jewishCalendar.getParshah())

    if !specialParasha.isEmpty {
        parasha += " / " + specialParasha
    }
    if !parasha.isEmpty {
        zmanimList.append(ZmanListEntry(title:parasha))
    } else {
        zmanimList.append(ZmanListEntry(title:"No Weekly Parasha".localized()))
    }
    let haftorah = WeeklySephardicHaftarot.getThisWeeksHaftarah(jCal: jewishCalendar)
    if !haftorah.text.isEmpty {
        // The label on its own line, then the haftarah (as the Wear OS app does)
        zmanimList.append(ZmanListEntry(title: (Locale.isHebrewLocale() ? "מפטירין:\n" : "Haftarah:\n\u{202B}")
            .appending("(")
            .appending(haftorah.source)
            .appending(") ")
            .appending(haftorah.text)))
    }
    syncCalendarDates()//reset
    if defaults.bool(forKey: "showShabbatMevarchim") {
        if (jewishCalendar.isShabbosMevorchim()) {
            zmanimList.append(ZmanListEntry(title: "שבת מברכים"))
        }
    }
    dateFormatter.dateFormat = "EEEE"
    hebrewDateFormatter.setLongWeekFormat(longWeekFormat: true)
    if Locale.isHebrewLocale() {
        zmanimList.append(ZmanListEntry(title:dateFormatter.string(from: zmanimCalendar.workingDate)))
    } else {
        zmanimList.append(ZmanListEntry(title:dateFormatter.string(from: zmanimCalendar.workingDate) + "\n" + "יום " + hebrewDateFormatter.formatDayOfWeek(jewishCalendar: jewishCalendar)))
    }
    hebrewDateFormatter.hebrewFormat = false
    let specialDay = jewishCalendar.getSpecialDay(addOmer:false)
    if !specialDay.isEmpty {
        zmanimList.append(ZmanListEntry(title:specialDay))
    }
    if jewishCalendar.isEruvTavshilimMadeToday() {
        zmanimList.append(ZmanListEntry(title: "Eruv Tavshilin".localized(), type: .eruvTavshilin))
    }
    let omerDay = jewishCalendar.addDayOfOmer(result: Array())
    if omerDay.count == 1 && !omerDay[0].isEmpty {
        zmanimList.append(ZmanListEntry(title:omerDay[0]))
    }
    if jewishCalendar.tomorrow().getDayOfWeek() == 7 && jewishCalendar.tomorrow().getYomTovIndex() == JewishCalendar.EREV_PESACH {
        zmanimList.append(ZmanListEntry(title: "Burn your Ḥametz today".localized(), type: .burnChametz))
    }
    if jewishCalendar.is3Weeks() {
        if jewishCalendar.is9Days() {
            if jewishCalendar.isShevuahShechalBo() {
                zmanimList.append(ZmanListEntry(title: "Shevuah Shechal Bo".localized()))
            } else {
                zmanimList.append(ZmanListEntry(title: "Nine Days".localized()))
            }
        } else {
            zmanimList.append(ZmanListEntry(title: "Three Weeks".localized()))
        }
    }
    if jewishCalendar.isRoshHashana() && jewishCalendar.isShmitaYear() {
        zmanimList.append(ZmanListEntry(title: "This year is a Shemita year".localized()))
    }
    let music = jewishCalendar.isOKToListenToMusic()
    if !music.isEmpty {
        zmanimList.append(ZmanListEntry(title: music))
    }
    let hallel = jewishCalendar.getHallelOrChatziHallel()
    if !hallel.isEmpty {
        zmanimList.append(ZmanListEntry(title: hallel))
    }
    let ulChaparatPesha = jewishCalendar.getIsUlChaparatPeshaSaid()
    if !ulChaparatPesha.isEmpty {
        zmanimList.append(ZmanListEntry(title: ulChaparatPesha))
    }
    zmanimList.append(ZmanListEntry(title:jewishCalendar.getTachanun()))
    if (jewishCalendar.isPurimMeshulash()) {
        zmanimList.append(ZmanListEntry(title: "No Tachanun in Yerushalayim or a Safek Mukaf Choma"))
    }
    let bircatHelevana = jewishCalendar.getBirchatLevanaStatus()
    if !bircatHelevana.isEmpty {
        zmanimList.append(ZmanListEntry(title: bircatHelevana, type: .birchatHalevana))
        if let nightfall = zmanimCalendar.getTzeitHacochavim(defaults: defaults),
           let dawn = getAlotHashacharDateForTomorrow() {
            let summary = getMoonSummary(czc: zmanimCalendar, start: nightfall, dawn: dawn)
            if !summary.isEmpty {
                zmanimList.append(ZmanListEntry(title: summary, type: .moonStatus))
            }
        }
    }
    if jewishCalendar.isBirkasHachamah() {
        zmanimList.append(ZmanListEntry(title: "Birkat Ha'Ḥamah is said today".localized()))
    }
    if Locale.isHebrewLocale() {
        dateFormatter.dateFormat = "H:mm"
    } else {
        dateFormatter.dateFormat = "h:mm aa"
    }
    dateFormatter.timeZone = timezone
    let tekufaSetting = defaults.integer(forKey: "tekufaOpinion")
    if (tekufaSetting == 0 && !defaults.bool(forKey: "LuachAmudeiHoraah")) || tekufaSetting == 1 {
        let tekufa = jewishCalendar.getTekufaAsDate()
        if tekufa != nil {
            if Calendar.current.isDate(tekufa!, inSameDayAs: userChosenDate) {
                zmanimList.append(ZmanListEntry(title: "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: tekufa!)))
                zmanimList = addTekufaLength(list: zmanimList, tekufa: tekufa, dateFormatter: dateFormatter)
            }
        }
        jewishCalendar.forward()
        let checkTomorrowForTekufa = jewishCalendar.getTekufaAsDate()
        if checkTomorrowForTekufa != nil {
            if Calendar.current.isDate(checkTomorrowForTekufa!, inSameDayAs: userChosenDate) {
                zmanimList.append(ZmanListEntry(title: "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: checkTomorrowForTekufa!)))
                zmanimList = addTekufaLength(list: zmanimList, tekufa: checkTomorrowForTekufa, dateFormatter: dateFormatter)
            }
        }
        jewishCalendar.workingDate = userChosenDate //reset
    } else if tekufaSetting == 2 || (tekufaSetting == 0 && defaults.bool(forKey: "LuachAmudeiHoraah")) {
        let tekufa = jewishCalendar.getTekufaAsDate(shouldMinus21Minutes: true)
        if tekufa != nil {
            if Calendar.current.isDate(tekufa!, inSameDayAs: userChosenDate) {
                zmanimList.append(ZmanListEntry(title: "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: tekufa!)))
                zmanimList = addTekufaLength(list: zmanimList, tekufa: tekufa, dateFormatter: dateFormatter)
            }
        }
        jewishCalendar.forward()
        let checkTomorrowForTekufa = jewishCalendar.getTekufaAsDate(shouldMinus21Minutes: true)
        if checkTomorrowForTekufa != nil {
            if Calendar.current.isDate(checkTomorrowForTekufa!, inSameDayAs: userChosenDate) {
                zmanimList.append(ZmanListEntry(title: "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: checkTomorrowForTekufa!)))
                zmanimList = addTekufaLength(list: zmanimList, tekufa: checkTomorrowForTekufa, dateFormatter: dateFormatter)
            }
        }
        jewishCalendar.workingDate = userChosenDate //reset
    } else {
        let tekufa = jewishCalendar.getTekufaAsDate()
        if tekufa != nil {
            if Calendar.current.isDate(tekufa!, inSameDayAs: userChosenDate) {
                zmanimList.append(ZmanListEntry(title: "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: tekufa!)))
            }
        }
        jewishCalendar.forward()
        let checkTomorrowForTekufa = jewishCalendar.getTekufaAsDate()
        if checkTomorrowForTekufa != nil {
            if Calendar.current.isDate(checkTomorrowForTekufa!, inSameDayAs: userChosenDate) {
                zmanimList.append(ZmanListEntry(title: "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: checkTomorrowForTekufa!)))
            }
        }
        jewishCalendar.workingDate = userChosenDate //reset
        
        let tekufaAH = jewishCalendar.getTekufaAsDate(shouldMinus21Minutes: true)
        if tekufaAH != nil {
            if Calendar.current.isDate(tekufaAH!, inSameDayAs: userChosenDate) {
                zmanimList.append(ZmanListEntry(title: "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: tekufaAH!)))
            }
        }
        jewishCalendar.forward()
        let checkTomorrowForAHTekufa = jewishCalendar.getTekufaAsDate(shouldMinus21Minutes: true)
        if checkTomorrowForAHTekufa != nil {
            if Calendar.current.isDate(checkTomorrowForAHTekufa!, inSameDayAs: userChosenDate) {
                zmanimList.append(ZmanListEntry(title: "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: checkTomorrowForAHTekufa!)))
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
        if earlierTekufa != nil && laterTekufa != nil && Calendar.current.isDate(earlierTekufa!, inSameDayAs: userChosenDate) {
            let halfHourBefore = earlierTekufa!.addingTimeInterval(-1800)
            let halfHourAfter = laterTekufa!.addingTimeInterval(1800)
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
        jewishCalendar.workingDate = userChosenDate //reset
    }
    
    zmanimList = ZmanimFactory.addZmanim(list: zmanimList, defaults: defaults, zmanimCalendar: zmanimCalendar, jewishCalendar: jewishCalendar)
    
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
    
    if defaults.bool(forKey: "showShmita") {
        switch (jewishCalendar.getYearOfShmitaCycle()) {
            case 1:
            zmanimList.append(ZmanListEntry(title: "First year of Shemita".localized()))
                break;
            case 2:
            zmanimList.append(ZmanListEntry(title: "Second year of Shemita".localized()))
                break;
            case 3:
            zmanimList.append(ZmanListEntry(title: "Third year of Shemita".localized()))
                break;
            case 4:
            zmanimList.append(ZmanListEntry(title: "Fourth year of Shemita".localized()))
                break;
            case 5:
            zmanimList.append(ZmanListEntry(title: "Fifth year of Shemita".localized()))
                break;
            case 6:
            zmanimList.append(ZmanListEntry(title: "Sixth year of Shemita".localized()))
                break;
            default:
            zmanimList.append(ZmanListEntry(title: "This year is a Shemita year".localized()))
                break;
        }
    }
    
    hebrewDateFormatter.hebrewFormat = true
    hebrewDateFormatter.useGershGershayim = false
    let dafYomi = jewishCalendar.getDafYomiBavli()
    if dafYomi != nil {
        zmanimList.append(ZmanListEntry(title:"Daf Yomi: ".localized() + hebrewDateFormatter.formatDafYomiBavli(daf: dafYomi!)))
    }
    let dateString = "1980-02-02"//Yerushalmi start date
    dateFormatter.dateFormat = "yyyy-MM-dd"
    let yerushalmiYomi = YerushalmiYomiCalculator.getDafYomiYerushalmi(jewishCalendar: jewishCalendar)
    if let targetDate = dateFormatter.date(from: dateString) {
        let comparisonResult = targetDate.compare(userChosenDate)
        if comparisonResult == .orderedDescending {
            print("The target date is before Feb 2, 1980.")
        } else if comparisonResult == .orderedAscending {
            if yerushalmiYomi != nil {
                zmanimList.append(ZmanListEntry(title:"Yerushalmi Vilna Yomi: ".localized() + hebrewDateFormatter.formatDafYomiYerushalmi(daf: yerushalmiYomi)))
            } else {
                zmanimList.append(ZmanListEntry(title:"No Yerushalmi Vilna Yomi".localized()))
            }
        }
    }
    return zmanimList
}

func getAlotHashacharDateForTomorrow() -> Date? {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = timezone
    let copy = zmanimCalendar.copy()
    copy.workingDate = cal.date(byAdding: .day, value: 1, to: userChosenDate) ?? userChosenDate.addingTimeInterval(86400)
    return copy.getAlotHashachar(defaults: defaults)
}

/// Describes the moon between nightfall and dawn: up until moonset, rising later, up all night, or not up.
/// Returns an empty string if it can't be computed.
private func getMoonSummary(czc: ComprehensiveZmanimCalendar,start: Date, dawn: Date) -> String {
    guard dawn > start else { return "" }

    let hebrew = Locale.isHebrewLocale()
    let label = hebrew ? "נראות הירח: " : "Moon Visibility: "

    do {
        let moon = try MoonTimes.compute()
            .on(start)
            .at(czc.geoLocation.latitude, czc.geoLocation.longitude)
            .timezone(timezone)
            .limit(dawn.timeIntervalSince(start)) // one night only, not a full day
            .execute()

        if moon.alwaysUp {
            return label + (hebrew ? "כל הלילה" : "all night")
        }
        if moon.alwaysDown {
            return label + (hebrew ? "לא נראה הלילה" : "none tonight")
        }

        let formatter = DateFormatter()
        formatter.timeZone = timezone
        formatter.dateFormat = hebrew ? "H:mm" : "h:mm aa"
        let from = hebrew ? "מ-" : "from "
        let until = hebrew ? "עד " : "until "

        let rise = moon.rise.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970) }
        let set = moon.set.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970) }

        switch (rise, set) {
        case let (rise?, set?):
            return rise < set
                ? label + from + formatter.string(from: rise) + " " + until + formatter.string(from: set)
                : label + until + formatter.string(from: set) + ", " + from + formatter.string(from: rise)
        case let (nil, set?):
            return label + until + formatter.string(from: set)  // up at nightfall, sets during the night
        case let (rise?, nil):
            return label + from + formatter.string(from: rise)  // rises during the night, up until dawn
        default:
            return ""
        }
    } catch {
        print(error) // the moon line is a bonus, still show everything else
        return ""
    }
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

func addTekufaLength(list: Array<ZmanListEntry>, tekufa: Date?, dateFormatter: DateFormatter) -> Array<ZmanListEntry> {
    var temp = list
    let halfHourBefore = tekufa!.addingTimeInterval(-1800)
    let halfHourAfter = tekufa!.addingTimeInterval(1800)
    if Locale.isHebrewLocale() {
        temp.append(ZmanListEntry(title: "Tekufa Length: ".localized()
            .appending(dateFormatter.string(from: halfHourAfter))
            .appending(" - ")
            .appending(dateFormatter.string(from: halfHourBefore))))
    } else {
        temp.append(ZmanListEntry(title: "Tekufa Length: ".localized()
            .appending(dateFormatter.string(from: halfHourBefore))
            .appending(" - ")
            .appending(dateFormatter.string(from: halfHourAfter))))
    }
    return temp
}

func setNextUpcomingZman() {
    var theZman: ZmanListEntry? = nil
    var zmanim = Array<ZmanListEntry>()
    var today = Date()
    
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

    zmanimCalendar.workingDate = userChosenDate//reset
    jewishCalendar.workingDate = userChosenDate//reset
    
    for entry in zmanim {
        let zman = entry.zman
        if zman != nil {
            if zman! > Date() && (theZman == nil || zman! < theZman?.zman ?? Date()) {
                theZman = entry
            }
        }
    }
    nextUpcomingZman = theZman
    saveComplicationZmanim(zmanim)
}

/// Gives the complication the zmanim still to come (today's and tomorrow's), as shown here, and reloads it when they changed.
private func saveComplicationZmanim(_ zmanim: [ZmanListEntry]) {
    let now = Date()
    let upcoming = zmanim
        .filter { $0.type.isZman && ($0.zman ?? .distantPast) > now }
        .sorted { $0.zman! < $1.zman! }
        .map { NextZmanimSnapshot.Zman(title: $0.title,
                                       time: $0.zman!.formatWithoutSeconds(timezone: timezone, secondTreatment: $0.secondTreatment),
                                       at: $0.zman!) }
    if NextZmanimSnapshot(zmanim: upcoming).save() {
        WidgetCenter.shared.reloadAllTimelines()
    }
}

func syncCalendarDates() {//with userChosenDate
    zmanimCalendar.workingDate = userChosenDate
    jewishCalendar.workingDate = userChosenDate
}

func getZmanimCalendarWithLocation(completion: @escaping (ROYZmanimCalendar) -> Void) {
    var locationName = ""
    var lat = 0.0
    var long = 0.0
    var elevation = 0.0
    var timezone = TimeZone.current
    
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
        // Show the last device location right away, so the screen is never empty while waiting for a fix (or if none comes),
        // then show the live location when it arrives.
        let saved = lastWatchDeviceLocation()
        if let saved {
            DispatchQueue.main.async {
                completion(watchCalendar(locationName: saved.name, lat: saved.lat, long: saved.long, timezone: saved.timezone))
            }
        }
        LocationManager.shared.getUserLocation { location in
            guard let location else {
                // Nothing saved yet either: try again later, unless the user turned location access off (then it can never work).
                let status = LocationManager.shared.manager.authorizationStatus
                if saved == nil && status != .denied && status != .restricted {
                    DispatchQueue.main.asyncAfter(deadline: .now() + LocationManager.timeout) {
                        getZmanimCalendarWithLocation(completion: completion)
                    }
                }
                return
            }
            LocationManager.shared.resolveLocationName(with: location) { name in
                let lat = location.coordinate.latitude
                let long = location.coordinate.longitude
                // If the name lookup failed but we are still at the saved spot, keep its name.
                var locationName = name ?? ""
                if locationName.isEmpty, let saved, CLLocation(latitude: saved.lat, longitude: saved.long).distance(from: location) < 5000 {
                    locationName = saved.name
                }
                saveWatchDeviceLocation(name: locationName, lat: lat, long: long, timezone: TimeZone.current)
                // The screen's state may only be changed on the main thread.
                DispatchQueue.main.async {
                    completion(watchCalendar(locationName: locationName, lat: lat, long: long, timezone: TimeZone.current))
                }
            }
        }
        return
    }
    let hadNoName = locationName.isEmpty
    if hadNoName {
        locationName = "Lat: " + String(lat) + " Long: " + String(long)
    }
    if hadNoName && defaults.bool(forKey: "setElevationToLastKnownLocation") {
        elevation = defaults.double(forKey: "elevation" + (defaults.string(forKey: "lastKnownLocation") ?? ""))
    } else if defaults.object(forKey: "elevation" + locationName) != nil {//if we have been here before, use the elevation saved for this location
        elevation = defaults.double(forKey: "elevation" + locationName)
    } else {//we have never been here before, get the elevation from online
            elevation = 0//undo any previous values
    }
    completion(ROYZmanim.calendar(geoLocation: GeoLocation(locationName: locationName, latitude: lat, longitude: long, elevation: elevation, timeZone: timezone.corrected()), defaults: defaults))
}

/// Builds the calendar for a place, with the elevation saved for it (or the last known location's, if the name is unknown).
private func watchCalendar(locationName: String, lat: Double, long: Double, timezone: TimeZone) -> ROYZmanimCalendar {
    var locationName = locationName
    var elevation = 0.0
    let hadNoName = locationName.isEmpty
    if hadNoName {
        locationName = "Lat: " + String(lat) + " Long: " + String(long)
    }
    if hadNoName && defaults.bool(forKey: "setElevationToLastKnownLocation") {
        elevation = defaults.double(forKey: "elevation" + (defaults.string(forKey: "lastKnownLocation") ?? ""))
    } else if defaults.object(forKey: "elevation" + locationName) != nil {//if we have been here before, use the elevation saved for this location
        elevation = defaults.double(forKey: "elevation" + locationName)
    }
    // the watch has no weather data: standard air, unless the phone's synced table covers this place (see SyncedZmanim)
    return ROYZmanim.calendar(geoLocation: GeoLocation(locationName: locationName, latitude: lat, longitude: long, elevation: elevation, timeZone: timezone.corrected()), defaults: defaults)
}

/// The last device location the watch found, used while waiting for a new one.
private func lastWatchDeviceLocation() -> (name: String, lat: Double, long: Double, timezone: TimeZone)? {
    if defaults.object(forKey: "watchLastDeviceLat") != nil {
        let timezone = TimeZone(identifier: defaults.string(forKey: "watchLastDeviceTimezone") ?? "") ?? TimeZone.current
        return (defaults.string(forKey: "watchLastDeviceName") ?? "", defaults.double(forKey: "watchLastDeviceLat"), defaults.double(forKey: "watchLastDeviceLong"), timezone)
    }
    guard defaults.object(forKey: "lastDeviceLat") != nil else { return nil }
    let timezone = TimeZone(identifier: defaults.string(forKey: "lastDeviceTimezone") ?? "") ?? TimeZone.current
    return (defaults.string(forKey: "lastDeviceLocationName") ?? "", defaults.double(forKey: "lastDeviceLat"), defaults.double(forKey: "lastDeviceLong"), timezone)
}

private func saveWatchDeviceLocation(name: String, lat: Double, long: Double, timezone: TimeZone) {
    defaults.set(name, forKey: "watchLastDeviceName")
    defaults.set(lat, forKey: "watchLastDeviceLat")
    defaults.set(long, forKey: "watchLastDeviceLong")
    defaults.set(timezone.identifier, forKey: "watchLastDeviceTimezone")
}

#Preview {
    ContentView()
}
