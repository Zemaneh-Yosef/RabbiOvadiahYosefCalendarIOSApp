//
//  LimudimView.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by Elyahu Jacobi on 2/7/25.
//

import SwiftUI
import KosherSwift
import ROYZmanimKit
import SwiftyJSON

struct LimudimView: View {
    @State var limudim: [ZmanListEntry] = []
    @State var hiloulot: [ZmanListEntry] = []
    
    @State var userChosenDate: Date = GlobalStruct.userChosenDate
    @Environment(\.scenePhase) private var scenePhase
    @State var datePickerIsVisible = false
    @State var hebrewDatePickerIsVisible = false
    
    @State private var selectedLimud: ZmanListEntry? // Track selected item
    @State private var selectedHiloula: ZmanListEntry? // Track selected item
    @State private var showLimudAlert = false
    @State private var isNasiYomi = false
    @State private var seeMore = false
    @State private var showSiddur = false
    @State private var shouldAdjust = true
    
    struct HilulaInfoRequest: Identifiable {
        let id = UUID()
        let title: String
        let desc: String
        let src: String
    }
    
    @State private var hilulaInfoRequest: HilulaInfoRequest? = nil
    
    func syncCalendarDates() {//with userChosenDate
        GlobalStruct.jewishCalendar.workingDate = userChosenDate
        GlobalStruct.userChosenDate = userChosenDate
        if isToday() && isAfterSunset() && shouldAdjust {
            GlobalStruct.jewishCalendar.forward()
        }
        updateLimudim()
        updateHillulot()
        if isToday() && isAfterSunset() && shouldAdjust {
            GlobalStruct.jewishCalendar.back()
        }
    }
    
    func isToday() -> Bool {
        return Calendar.current.isDate(Date(), inSameDayAs: userChosenDate)
    }
    
    func isAfterSunset() -> Bool {
        guard GlobalStruct.hasPlace else { return false } // no sunset to go by: the date alone
        let zmanim = ROYZmanim.calendar(geoLocation: GlobalStruct.geoLocation, defaults: UserDefaults.getMyUserDefaults())
        zmanim.workingDate = userChosenDate
        return Date() > zmanim.getSunset() ?? Date()
    }
    
    func limudTitle() -> String {
        if isNasiYomi {
            return selectedLimud?.title.replacingOccurrences(of: "Daily Nasi: ".localized(), with: "") ?? ""
        }
        return "Open Sefaria Link for: ".localized()
            .appending(selectedLimud?.title ?? "")
            .replacingOccurrences(of: "Daf Yomi: ".localized(), with: "")
            .replacingOccurrences(of: "Yerushalmi Vilna Yomi: ".localized(), with: "")
            .replacingOccurrences(of: "Mishna Yomi: ".localized(), with: "")
            .replacingOccurrences(of: "Halacha Yomi: ".localized(), with: "")
            .appending("?")
    }
    
    func updateLimudim() {
        limudim = Self.limudim(on: GlobalStruct.jewishCalendar, seeMore: seeMore)
    }

    /// The day's limudim; `seeMore` adds the ones under "See more...".
    static func limudim(on jewishCalendar: JewishCalendar, seeMore: Bool) -> [ZmanListEntry] {
        var limudim: [ZmanListEntry] = []
        let hebrewDateFormatter = HebrewDateFormatter()
        hebrewDateFormatter.hebrewFormat = true
        hebrewDateFormatter.useGershGershayim = false
        let dafYomi = jewishCalendar.getDafYomiBavli()
        if dafYomi != nil {
            limudim.append(ZmanListEntry(title:"Daf Yomi: ".localized() + hebrewDateFormatter.formatDafYomiBavli(daf: dafYomi!)))
        }
        let yerushalmiYomi = YerushalmiYomiCalculator.getDafYomiYerushalmi(jewishCalendar: jewishCalendar)
        if yerushalmiYomi != nil {
            limudim.append(ZmanListEntry(title:"Yerushalmi Vilna Yomi: ".localized() + hebrewDateFormatter.formatDafYomiYerushalmi(daf: yerushalmiYomi)))
        } else {
            limudim.append(ZmanListEntry(title:"No Yerushalmi Vilna Yomi".localized()))
        }
        let mishnaYomi = MishnaYomi().getMishnaYomi(jewishCalendar: jewishCalendar, useHebrewText: true)
        if mishnaYomi != nil {
            limudim.append(ZmanListEntry(title: "Mishna Yomi: ".localized() + (mishnaYomi ?? "")))
        }
        let halachaSegments = HalachaYomi.getDailyLearning(date: jewishCalendar.workingDate)
        if halachaSegments != nil {
            var halacha = halachaSegments![0].bookName.appending(" ")
            for segment in halachaSegments! {
                halacha = halacha.appending(hebrewDateFormatter.formatHebrewNumber(number: segment.siman)
                    .appending(" ")
                    .appending(segment.seifim)
                    .appending(", "))
            }
            let endIndex = halacha.index(before: halacha.endIndex)
            let endIndex2 = halacha.index(before: endIndex)
            // remove last two characters
            limudim.append(ZmanListEntry(title: "Halacha Yomi: ".localized() + String(halacha[..<endIndex2])))
        }
        
        if !seeMore {
            return limudim
        }
        
        limudim.append(ZmanListEntry(title: "Daily Chafetz Chaim: ".localized() + ChafetzChayimYomi.getChafetzChayimYomi(jewishCalendar: jewishCalendar)))
        
        var dailyMonthlyTehilim: Array<String>
        if (Locale.isHebrewLocale()) {
            dailyMonthlyTehilim = [
                "א - ט",       // 1 - 9
                "י - יז",      // 10 - 17
                "יח - כב",     // 18 - 22
                "כג - כח",     // 23 - 28
                "כט - לד",     // 29 - 34
                "לה - לח",     // 35 - 38
                "לט - מג",     // 39 - 43
                "מד - מח",     // 44 - 48
                "מט - נד",     // 49 - 54
                "נה - נט",     // 55 - 59
                "ס - סה",      // 60 - 65
                "סו - סח",     // 66 - 68
                "סט - עא",     // 69 - 71
                "עב - עו",     // 72 - 76
                "עז - עח",     // 77 - 78
                "עט - פב",     // 79 - 82
                "פג - פז",     // 83 - 87
                "פח - פט",     // 88 - 89
                "צ - צו",      // 90 - 96
                "צז - קג",     // 97 - 103
                "קד - קה",     // 104 - 105
                "קו - קז",     // 106 - 107
                "קח - קיב",    // 108 - 112
                "קיג - קיח",   // 113 - 118
                "קיט:א - קיט:צו", // 119:1 - 119:96
                "קיט:צז - קיט:קעו", // 119:97 - 119:176
                "קכ - קלד",     // 120 - 134
                "קלה - קלט",     // 135 - 139
                "קמ - " + (jewishCalendar.getDaysInJewishMonth() == 29 ? "קנ" : "קמה"), // 140 - 150 or 145
                "קמה - קנ"       // 145 - 150
            ]
        } else {
            dailyMonthlyTehilim = [
                "1 - 9",
                "10 - 17",
                "18 - 22",
                "23 - 28",
                "29 - 34",
                "35 - 38",
                "39 - 43",
                "44 - 48",
                "49 - 54",
                "55 - 59",
                "60 - 65",
                "66 - 68",
                "69 - 71",
                "72 - 76",
                "77 - 78",
                "79 - 82",
                "83 - 87",
                "88 - 89",
                "90 - 96",
                "97 - 103",
                "104 - 105",
                "106 - 107",
                "108 - 112",
                "113 - 118",
                "119:1 - 119:96",
                "119:97 - 119:176",
                "120 - 134",
                "135 - 139",
                "140 - \(jewishCalendar.getDaysInJewishMonth() == 29 ? String(150) : String(145))",
                "145 - 150"]
        }
        limudim.append(ZmanListEntry(title: "Daily Tehilim ".localized() + "(Monthly)".localized() + ": " + dailyMonthlyTehilim[jewishCalendar.getJewishDayOfMonth() - 1]))
        
        var dailyWeeklyTehilim: Array<String>
        if (Locale.isHebrewLocale()) {
            dailyWeeklyTehilim = [
                "א - כט",      // 1 - 29
                "ל - נ",       // 30 - 50
                "נא - עב",     // 51 - 72
                "עג - פט",     // 73 - 89
                "צ - קו",      // 90 - 106
                "קז - קיט",    // 107 - 119
                "קכ - קנ"      // 120 - 150
            ]
        } else {
            dailyWeeklyTehilim = [
                "1 - 29",
                "30 - 50",
                "51 - 72",
                "73 - 89",
                "90 - 106",
                "107 - 119",
                "120 - 150"
            ]
        }
        limudim.append(ZmanListEntry(title: "Daily Tehilim ".localized() + "(Weekly)".localized() + ": " + dailyWeeklyTehilim[jewishCalendar.getDayOfWeek() - 1]))
        
        let dailyMishnehTorah = DailyMishnehTorah.getDailyLearning(date: jewishCalendar.workingDate)
        if dailyMishnehTorah != nil {
            limudim.append(ZmanListEntry(title: "Rambam Yomi: ".localized()
                .appending(dailyMishnehTorah!.bookName)
                .appending(" ")
                .appending(dailyMishnehTorah!.chapter)))
        }
        let dailyMishnehTorah3 = DailyMishnehTorah.getDailyLearning3(date: jewishCalendar.workingDate)
        if dailyMishnehTorah3 != nil {
            var rambam3Learnings = ""
            for reading in dailyMishnehTorah3! {
                rambam3Learnings = rambam3Learnings
                    .appending(reading.bookName)
                    .appending(" ")
                    .appending(reading.chapter)
                    .appending("\n")
            }
            let endIndex = rambam3Learnings.index(before: rambam3Learnings.endIndex)
            // remove last \n character
            limudim.append(ZmanListEntry(title: "Rambam Yomi 3 Chapters: ".localized().appending("\n").appending(String(rambam3Learnings[..<endIndex]))))
        }
        
        if (jewishCalendar.getJewishMonth() == JewishCalendar.NISSAN) {
            let title = NisanLimudYomi.getNisanLimudYomiTitle(day: jewishCalendar.getJewishDayOfMonth());
            let reading = NisanLimudYomi.getNisanLimudYomiReading(day: jewishCalendar.getJewishDayOfMonth());
            
            if (!title.isEmpty) {
                limudim.append(ZmanListEntry(title: "Daily Nasi: ".localized() + title, desc: reading));
            }
        }
        return limudim
    }
    
    // Method to load JSON from the file and decode it into a Swift object
    func updateHillulot() {
        hiloulot = Self.hillulot(on: GlobalStruct.jewishCalendar)
    }

    static func hillulot(on jewishCalendar: JewishCalendar) -> [ZmanListEntry] {
        var hiloulot: [ZmanListEntry] = []
        // Get the file path for the JSON file
        if let path = Bundle.main.path(forResource: Locale.isHebrewLocale() ? "hiloulah_he" : "hiloulah_en", ofType: "json") {
            do {
                // Read the JSON file as Data
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                
                // Parse the data using SwiftyJSON
                let json = try JSON(data: data)
                
                var month = jewishCalendar.getNissanStartingJewishMonth()
                if month == 13 && !jewishCalendar.isJewishLeapYear() {// edge case for Adar in non leap years
                    month = 12
                }
                let day = jewishCalendar.getJewishDayOfMonth()
                var monthString: String
                var dayString: String
                if month <= 9 {
                    monthString = "0\(month)"
                } else {
                    monthString = String(month)
                }
                if day <= 9 {
                    dayString = "0\(day)"
                } else {
                    dayString = String(day)
                }
                // Retrieve the array from the JSON for the currentDate
                if let currentHillulot = json["\(monthString)\(dayString)"].array {
                    
                    // Loop through the array of hillulot
                    for hillula in currentHillulot {
                        var entry = ZmanListEntry(title: "")
                        if let name = hillula["name"].string {
                            entry.title = name
                        }
                        
                        if let src = hillula["desc"].string {
                            entry.desc = src
                        }
                        
                        if let src = hillula["src"].string {
                            entry.src = src
                        }
                        hiloulot.append(entry)
                    }
                }
                if month == 12 && !jewishCalendar.isJewishLeapYear() { // plain Adar gets both Adars' hillulot; in a leap year Adar II's stay in Adar II, as on Android
                    // Retrieve the array from the JSON for the other Adar
                    if let currentHillulot = json["13\(dayString)"].array {
                        
                        // Loop through the array of hillulot and do not add duplicates
                        for hillula in currentHillulot {
                            var entry = ZmanListEntry(title: "")
                            if let name = hillula["name"].string {
                                entry.title = name
                            }
                            
                            if let src = hillula["desc"].string {
                                entry.desc = src
                            }
                            
                            if let src = hillula["src"].string {
                                entry.src = src
                            }
                            
                            if !hiloulot.contains(where: { $0.title == entry.title }) {
                                hiloulot.append(entry)
                            }
                        }
                    }
                }
            } catch {
                print("Error reading or parsing the hillulot JSON file: \(error)")
            }
        }
        return hiloulot
    }
    
    func alerts(view: any View) -> some View {
        let result = view.overlay {
            ZStack {
                if datePickerIsVisible {
                    VStack {
                        DatePicker("", selection: $userChosenDate, displayedComponents: .date)
                            .labelsHidden()
                            .datePickerStyle(.graphical)
                            .onChange(of: userChosenDate) { newValue in
                                syncCalendarDates()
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
                                syncCalendarDates()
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
        return AnyView(result)
    }
    
    private func centeredButton(title: String, action: @escaping () -> Void) -> some View {
        HStack {
            Text("").frame(maxWidth: 0)
            Spacer()
            Button(title, action: action)
                .frame(maxWidth: .infinity, alignment: .center)
            Spacer()
        }
    }
    
    var mainLimudList: some View {
        VStack {
            List {
                Section {
                    Text(getDateString())
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .onTapGesture {
                            datePickerIsVisible.toggle()
                        }
                }
                
                Section(header: Label("Limudim", systemImage: "book")) {
                    if limudim.isEmpty {
                        Text("No limudim available")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    
                    ForEach(limudim.indices, id: \.self) { index in
                        let limud = limudim[index]
                        
                        centeredButton(title: limud.title) {
                            selectedLimud = limud
                            showLimudAlert = shouldShowAlert(title: limud.title)
                            isNasiYomi = limud.title.contains("Daily Nasi: ".localized())
                        }
                        .lineLimit(limud.title.contains("Rambam Yomi 3 Chapters: ".localized()) ? 4 : 1)
                        .minimumScaleFactor(0.5)
                        .multilineTextAlignment(.center)
                    }
                    
                    if !seeMore && limudim.count >= 4 {
                        centeredButton(title: "See more...") {
                            seeMore = true
                            syncCalendarDates()
                        }
                    }
                }
                .alert(limudTitle(), isPresented: $showLimudAlert) {
                    if !isNasiYomi {
                        Button("OK") {
                            openSefariaLink(selectedLimud: selectedLimud)
                        }
                    }
                    Button("Dismiss", role: .cancel) {
                        isNasiYomi = false
                    }
                } message: {
                    if isNasiYomi {
                        Text(selectedLimud?.desc ?? "")
                    } else {
                        Text("This will open the Sefaria website or app in a new window.")
                    }
                }
                .textCase(nil)
                
                // Hillulot
                Section(header: Label("Hillulot", systemImage: "flame")) {
                    ForEach(hiloulot, id: \.title) { hiloula in
                        HStack {
                            Text("").frame(maxWidth: 0)
                            Spacer()
                            Button(hiloula.title) {
                                hilulaInfoRequest = HilulaInfoRequest(title: hiloula.title, desc: hiloula.desc, src: hiloula.src)
                            }
                            .font(.title3.bold())
                            .minimumScaleFactor(0.5)
                            .lineLimit(1)
                            .allowsTightening(true)
                            .frame(maxWidth: .infinity, alignment: .center)
                            Spacer()
                        }
                    }
                }
            }.listStyle(.insetGrouped)
            NavigationLink("", isActive: $showSiddur) { UIKitSiddurControllerView().navigationBarTitleDisplayMode(.inline)// fix for iOS 15/16
                .applyToolbarHidden() }.hidden()// Temp
                .coversDailySummary("1:siddur", showSiddur)// the iPad sidebar slides away
        }
    }
    
    var body: some View {
        alerts(view: mainLimudList)
        .refreshable {
            userChosenDate = Date()
            syncCalendarDates()
        }
        .onAppear {
            userChosenDate = GlobalStruct.userChosenDate
            syncCalendarDates()
        }
        .onReceive(NotificationCenter.default.publisher(for: GlobalStruct.placeDidChange)) { _ in
            syncCalendarDates() // another sunset
        }
        .onReceive(TabRouter.shared.$requestedPage) { page in
            guard page == .limudim else { return }
            DispatchQueue.main.async {
                TabRouter.shared.requestedPage = nil
                showSiddur = false
                hilulaInfoRequest = nil
                shouldAdjust = true
                userChosenDate = Date() // what was asked for is today's
                syncCalendarDates()
            }
        }
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .active {
                _ = GlobalStruct.resetChosenDateIfUserWasAway()
                userChosenDate = GlobalStruct.userChosenDate
                syncCalendarDates()
            } else if newPhase == .background {
                GlobalStruct.lastTimeUserWasInApp = Date()
            }
        }
        .sheet(item: $hilulaInfoRequest, onDismiss: nil) { request in
            LimudEntryInfoView(entryTitle: request.title,
            entryDesc: request.desc
                .appending("\n-----\n")
                .appending(request.src))
        }
        HStack {
            Button {
                if isToday() && isAfterSunset() && shouldAdjust {
                    shouldAdjust = false
                } else {
                    userChosenDate = userChosenDate.advanced(by: -86400)
                }
                syncCalendarDates()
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
                userChosenDate = userChosenDate.advanced(by: 86400)
                syncCalendarDates()
                if isToday() {
                    shouldAdjust = true
                }
            } label: {
                Image(systemName: "arrowtriangle.forward.fill").resizable().scaledToFit().frame(width: 18, height: 18)
            }
            .padding(.trailing, 2)
        }.padding(.init(top: 2, leading: 0, bottom: 8, trailing: 0))
    }
    
    func shouldShowAlert(title: String) -> Bool {
        if title.contains("Daily Tehilim ".localized()) {
            // the same day the list shows (after sunset, the next day)
            let shift = isToday() && isAfterSunset() && shouldAdjust
            if shift {
                GlobalStruct.jewishCalendar.forward()
            }
            if title.contains("(Monthly)".localized()) {
                let monthlyTehilim = [1, 10, 18, 23, 29, 35, 39, 44, 49, 55, 60, 66, 69, 72, 77, 79, 83, 88, 90, 97, 104, 106, 108, 113, 119, 119, 120, 135, 140, 145]
                GlobalStruct.tehilimToScrollTo = monthlyTehilim[GlobalStruct.jewishCalendar.getJewishDayOfMonth() - 1]
            }
            if title.contains("(Weekly)".localized()) {
                let weeklyTehilim = [1, 30, 51, 73, 90, 107, 120]
                GlobalStruct.tehilimToScrollTo = weeklyTehilim[GlobalStruct.jewishCalendar.getDayOfWeek() - 1]
            }
            if shift {
                GlobalStruct.jewishCalendar.back()
            }
            GlobalStruct.chosenPrayer = "Tehilim"
            showSiddur = true
        }
        
        if title.contains("Daf Yomi: ".localized()) ||
            title.contains("Yerushalmi Vilna Yomi: ".localized()) ||
            title.contains("Mishna Yomi: ".localized()) ||
            title.contains("Halacha Yomi: ".localized()) ||
            title.contains("Daily Nasi: ".localized()) {
            return true
        } else {
            return false
        }
    }
    
    func getDateString() -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "d MMMM, yyyy"
        dateFormatter.timeZone = GlobalStruct.geoLocation.timeZone
        var date = dateFormatter.string(from: userChosenDate)

        let hebrewDateFormatter = HebrewDateFormatter().withCorrectEnglishMonths()
        if isToday() && isAfterSunset() && shouldAdjust {
            GlobalStruct.jewishCalendar.forward()
        }
        var hebrewDate = hebrewDateFormatter.format(jewishCalendar: GlobalStruct.jewishCalendar)
        if Locale.isHebrewLocale() {
            hebrewDateFormatter.hebrewFormat = true
            hebrewDate = hebrewDateFormatter.format(jewishCalendar: GlobalStruct.jewishCalendar)
        }
        if isToday() && isAfterSunset() && shouldAdjust {
            GlobalStruct.jewishCalendar.back()
        }
        
        if isToday() {
            if isAfterSunset() && shouldAdjust {
                date += "   🌙   " + hebrewDate
            } else {
                date += "   ☀️   " + hebrewDate
            }
        } else {
            date += "       " + hebrewDate
        }
        return date
    }
    
    /// The masechtot in English letters, as Sefaria's links have them.
    static let masechtotBavli = ["Berakhot", "Shabbat", "Eruvin", "Pesachim", "Shekalim",
        "Yoma", "Sukkah", "Beitzah", "Rosh_Hashanah", "Taanit", "Megillah", "Moed_Katan", "Chagigah", "Yevamot",
        "Ketubot", "Nedarim", "Nazir", "Sotah", "Gittin", "Kiddushin", "Bava_Kamma", "Bava_Metzia", "Bava_Batra",
        "Sanhedrin", "Makkot", "Shevuot", "Avodah_Zarah", "Horayot", "Zevachim", "Menachot", "Chullin", "Bekhorot",
        "Arakhin", "Temurah", "Keritot", "Meilah", "Kinnim", "Tamid", "Midot", "Niddah" ]
    static let masechtotYerushalmi = ["Berakhot", "Peah", "Demai", "Kilayim", "Sheviit",
        "Terumot", "Maasrot", "Maaser_Sheni", "Challah", "Orlah", "Bikkurim", "Shabbat", "Eruvin", "Pesachim",
        "Beitzah", "Rosh_Hashanah", "Yoma", "Sukkah", "Taanit", "Shekalim", "Megillah", "Chagigah", "Moed_Katan",
        "Yevamot", "Ketubot", "Sotah", "Nedarim", "Nazir", "Gittin", "Kiddushin", "Bava_Kamma", "Bava_Metzia",
        "Bava_Batra", "Shevuot", "Makkot", "Sanhedrin", "Avodah_Zarah", "Horayot", "Niddah", "No Daf Today" ]

    func openSefariaLink(selectedLimud: ZmanListEntry?) {
        // the same day the list shows (after sunset, the next day), undone below with the same flag
        let shift = isToday() && isAfterSunset() && shouldAdjust
        if shift {
            GlobalStruct.jewishCalendar.forward()
        }
        if selectedLimud!.title.contains("Daf Yomi: ".localized()) {
            let dafObject = YomiCalculator.getDafYomiBavli(jewishCalendar: GlobalStruct.jewishCalendar)
            if dafObject != nil {
                dafObject!.setMasechtaTransliterated(masechtosBavliTransliterated: Self.masechtotBavli)
                let masechta = dafObject!.getMasechtaTransliterated()
                let daf = dafObject!.getDaf()
                
                var dafYomiLink: String
                switch masechta {
                case "Shekalim":
                    dafYomiLink = "https://www.sefaria.org/Jerusalem_Talmud_\(masechta).\(daf)a"
                case "Kinnim", "Midot":
                    dafYomiLink = "https://www.dafyomi.org/index.php?masechta=meilah&daf=\(daf)a"
                case "Meilah":
                    if daf == 22 {
                        dafYomiLink = "https://www.dafyomi.org/index.php?masechta=meilah&daf=22a"
                    } else {
                        dafYomiLink = "https://www.sefaria.org/\(masechta).\(daf)a"
                    }
                default:
                    dafYomiLink = "https://www.sefaria.org/\(masechta).\(daf)a"
                }
                
                if let url = URL(string: dafYomiLink) {
                    UIApplication.shared.open(url)
                }
            }
        } else if selectedLimud!.title.contains("Yerushalmi Vilna Yomi: ".localized()) {
            let dafYomiYerushalmi = YerushalmiYomiCalculator.getDafYomiYerushalmi(jewishCalendar: GlobalStruct.jewishCalendar)
            if dafYomiYerushalmi != nil {
                dafYomiYerushalmi!.setYerushalmiMasechtaTransliterated(masechtosYerushalmiTransliterated: Self.masechtotYerushalmi)
                YerushalmiSefariaLink.link(masechta: dafYomiYerushalmi!.getYerushalmiMasechtaTransliterated(), daf: dafYomiYerushalmi!.getDaf()) { url in
                    if let url {
                        UIApplication.shared.open(url)
                    }
                }
            }
        } else if selectedLimud!.title.contains("Mishna Yomi: ".localized()) {
            let mishnaYomi = MishnaYomi(jewishCalendar: GlobalStruct.jewishCalendar, useHebrewText: false)
            if mishnaYomi.getMishnaYomi(jewishCalendar: GlobalStruct.jewishCalendar, useHebrewText: false) != nil {
                let mishnaYomiLink = "https://www.sefaria.org/".appending((mishnaYomi.sFirstMasechta == "Avot" ? "" : "Mishnah_")) // apparently Pirkei Avot link is missing the Mishnah_ part
                    .appending(replaceWithSefariaNames(masechta: mishnaYomi.sFirstMasechta))
                    .appending(".")
                    .appending(String(mishnaYomi.sFirstPerek))
                    .appending(".")
                    .appending(String(mishnaYomi.sFirstMishna))
                if let url = URL(string: mishnaYomiLink) {
                    UIApplication.shared.open(url)
                }
            }
        } else if selectedLimud!.title.contains("Halacha Yomi: ".localized()) {
            let halachaYomi = HalachaYomi.getDailyLearning(date: GlobalStruct.jewishCalendar.workingDate)
            if halachaYomi != nil {
                let halachaYomiLink = "https://www.sefaria.org/".appending((halachaYomi![0].bookName == "שו\"ע - או\"ח" ? "Shulchan_Arukh%2C_Orach_Chayim." : "Kitzur_Shulchan_Arukh."))
                    .appending(String(halachaYomi![0].siman))
                    .appending(".")
                    .appending(String(halachaYomi![0].firstSeif))
                if let url = URL(string: halachaYomiLink) {
                    UIApplication.shared.open(url)
                }
            }
        }
        if shift {
            GlobalStruct.jewishCalendar.back()
        }
    }
}

private func replaceWithSefariaNames(masechta: String) -> String {
    switch (masechta) {
    case "Berachot": return "Berakhot";
    case "Maaser Sheni": return "Maaser_Sheni";
    case "Bikurim": return "Bikkurim";
    case "Rosh Hashanah": return "Rosh_Hashanah";
    case "Taanit": return "Ta'anit";
    case "Moed Katan": return "Moed_Katan";
    case "Avodah Zarah": return "Avodah_Zarah";
    case "Avot": return "Pirkei_Avot";
    case "Horiyot": return "Horayot";
    case "Bechorot": return "Bekhorot";
    case "Arachin": return "Arakhin";
    case "Midot": return "Middot";
    case "Keilim": return "Kelim";
    case "Ohalot": return "Oholot";
    case "Machshirin": return "Makhshirin";
    case "Tevul Yom": return "Tevul_Yom";
    case "Uktzin": return "Oktzin";
    default:
        return masechta; // If no match is found, return the original string
    };
}

#Preview {
    LimudimView()
}
