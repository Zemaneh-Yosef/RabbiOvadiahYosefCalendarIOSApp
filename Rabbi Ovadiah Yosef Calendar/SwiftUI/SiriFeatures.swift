//
//  SiriFeatures.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  What Siri, Spotlight and the Shortcuts app can do besides the zemanim (SiriZmanim.swift): open a page or a prayer, and tell the
//  day's limudim, hillulot, molad, netz countdown, direction of Jerusalem and what is said today, each with a button to its page.
//  The answers are the pages' own (their functions, the user's settings and place).
//
//  The phrases are in ZmanimShortcuts, at the end; an app can have 10 shortcuts, and all are used. Their Hebrew is in
//  he.lproj/AppShortcuts.strings, and other names for the app are in Info.plist (INAlternativeAppNames).
//  Saved shortcuts hold the enums' raw values and the intents' names: never change one.
//

import AppIntents
import SwiftUI
import KosherSwift
import ROYZmanimKit
import SwiftyJSON

// MARK: - Opening pages

@available(iOS 17.0, *)
enum SiriPage: String, AppEnum {
    case zmanim = "zmanim"
    case limudim = "limudim"
    case hillulot = "hillulot"
    case siddur = "siddur"
    case netz = "netz"
    case molad = "molad"
    case jerusalem = "jerusalem"
    case horizon = "horizon"
    case location = "location"
    case elevation = "elevation"
    case settings = "settings"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Page"

    static let caseDisplayRepresentations: [SiriPage: DisplayRepresentation] = [
        .zmanim: DisplayRepresentation(title: "Zemanim", synonyms: ["Zmanim", "today's times"]),
        .limudim: DisplayRepresentation(title: "Limudim", synonyms: ["daily learning"]),
        .hillulot: DisplayRepresentation(title: "Hillulot", synonyms: ["Hillulos", "yahrzeits"]),
        .siddur: DisplayRepresentation(title: "Siddur", synonyms: ["prayers"]),
        .netz: DisplayRepresentation(title: "Netz Countdown", synonyms: ["sunrise countdown"]),
        .molad: DisplayRepresentation(title: "Molad Calculator", synonyms: ["Molad"]),
        .jerusalem: DisplayRepresentation(title: "Jerusalem Direction", synonyms: ["compass", "direction of Jerusalem"]),
        .horizon: DisplayRepresentation(title: "Horizon"),
        .location: DisplayRepresentation(title: "Search For A Place", synonyms: ["change location"]),
        .elevation: DisplayRepresentation(title: "Elevation"),
        .settings: DisplayRepresentation(title: "Settings")
    ]

    var page: AppPage {
        switch self {
        case .zmanim: return .zmanim
        case .limudim, .hillulot: return .limudim // one page
        case .siddur: return .siddur(prayer: nil)
        case .netz: return .netz
        case .molad: return .molad
        case .jerusalem: return .jerusalemDirection
        case .horizon: return .horizon
        case .location: return .location
        case .elevation: return .elevation
        case .settings: return .settings
        }
    }
}

@available(iOS 17.0, *)
struct OpenPageIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Page"
    static let description = IntentDescription("Opens a page of the app.")
    static let openAppWhenRun = true

    @Parameter(title: "Page")
    var page: SiriPage

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$page)") }

    init() {}
    init(_ page: SiriPage) { self.page = page }

    @MainActor
    func perform() async throws -> some IntentResult {
        TabRouter.shared.open(page.page)
        return .result()
    }
}

@available(iOS 17.0, *)
enum SiriPrayer: String, AppEnum {
    case shacharit = "shacharit"
    case mussaf = "mussaf"
    case mincha = "mincha"
    case arvit = "arvit"
    case selichot = "selichot"
    case omer = "omer"
    case chanukah = "chanukah"
    case havdalah = "havdalah"
    case shemaBeforeBed = "shemaBeforeBed"
    case tikkunChatzot = "tikkunChatzot"
    case tehilim = "tehilim"
    case birkatHamazon = "birkatHamazon"
    case meEinShalosh = "meEinShalosh"
    case tefilatHaderech = "tefilatHaderech"
    case siyum = "siyum"
    case birkatHalevana = "birkatHalevana"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Prayer"

    static let caseDisplayRepresentations: [SiriPrayer: DisplayRepresentation] = [
        .shacharit: DisplayRepresentation(title: "Shacharit", synonyms: ["Shacharis", "the morning prayer"]),
        .mussaf: DisplayRepresentation(title: "Mussaf"),
        .mincha: DisplayRepresentation(title: "Mincha", synonyms: ["the afternoon prayer"]),
        .arvit: DisplayRepresentation(title: "Arvit", synonyms: ["Maariv", "the evening prayer"]),
        .selichot: DisplayRepresentation(title: "Selichot", synonyms: ["Selichos"]),
        .omer: DisplayRepresentation(title: "Sefirat HaOmer", synonyms: ["counting the Omer"]),
        .chanukah: DisplayRepresentation(title: "Chanukah candle lighting", synonyms: ["Hadlakat Nerot Chanukah"]),
        .havdalah: DisplayRepresentation(title: "Havdalah"),
        .shemaBeforeBed: DisplayRepresentation(title: "Shema before bed", synonyms: ["Kriat Shema She'al Hamita", "bedtime Shema"]),
        .tikkunChatzot: DisplayRepresentation(title: "Tikkun Chatzot"),
        .tehilim: DisplayRepresentation(title: "Tehilim", synonyms: ["Psalms"]),
        .birkatHamazon: DisplayRepresentation(title: "Birkat HaMazon", synonyms: ["Bentching", "grace after meals"]),
        .meEinShalosh: DisplayRepresentation(title: "Me'ein Shalosh", synonyms: ["Al Hamichya"]),
        .tefilatHaderech: DisplayRepresentation(title: "Tefilat HaDerech", synonyms: ["the traveler's prayer"]),
        .siyum: DisplayRepresentation(title: "Siyum Masechet", synonyms: ["Siyum"]),
        .birkatHalevana: DisplayRepresentation(title: "Birkat HaLevana", synonyms: ["Kiddush Levana"])
    ]

    /// Its name in the siddur (`GlobalStruct.chosenPrayer`).
    var siddurName: String {
        switch self {
        case .shacharit: return "Shacharit"
        case .mussaf: return "Mussaf"
        case .mincha: return "Mincha"
        case .arvit: return "Arvit"
        case .selichot: return "Selichot"
        case .omer: return "Sefirat HaOmer"
        case .chanukah: return "Hadlakat Neirot Chanuka"
        case .havdalah: return "Havdala"
        case .shemaBeforeBed: return "Kriat Shema SheAl Hamita"
        case .tikkunChatzot: return "Tikkun Chatzot"
        case .tehilim: return "Tehilim"
        case .birkatHamazon: return "Birchat Hamazon"
        case .meEinShalosh: return "Birchat MeEyin Shalosh"
        case .tefilatHaderech: return "Tefilat HaDerech"
        case .siyum: return "Seder Siyum Masechet"
        case .birkatHalevana: return "Birchat Halevana"
        }
    }
}

@available(iOS 17.0, *)
struct OpenPrayerIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Prayer"
    static let description = IntentDescription("Opens a prayer in the siddur.")
    static let openAppWhenRun = true

    @Parameter(title: "Prayer")
    var prayer: SiriPrayer

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$prayer)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        TabRouter.shared.open(.siddur(prayer: prayer.siddurName))
        return .result()
    }
}

// MARK: - Answers

/// An answer: what is said, and what is shown with it.
@available(iOS 17.0, *)
struct SiriAnswer {
    struct Row: Hashable {
        var title = ""
        var text: String
    }

    /// Siri reads this aloud, so in English it has no Hebrew letters.
    var spoken: String
    var rows: [Row]
    var footnote: String
    var page: SiriPage

    /// Whether it can be read aloud in the app's language.
    static func canSay(_ text: String) -> Bool {
        Locale.isHebrewLocale() || !text.unicodeScalars.contains { (0x0590...0x05FF).contains($0.value) }
    }
}

@available(iOS 17.0, *)
struct SiriAnswerView: View {
    let answer: SiriAnswer
    /// More rows than this don't fit in Siri's card.
    private static let maxRows = 7

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(answer.rows.prefix(Self.maxRows), id: \.self) { row in
                VStack(alignment: .leading, spacing: 2) {
                    if !row.title.isEmpty { Text(verbatim: row.title).font(.footnote).foregroundStyle(.secondary) }
                    Text(verbatim: row.text).font(.headline)
                }
            }
            if answer.rows.count > Self.maxRows {
                Text("and \(answer.rows.count - Self.maxRows) more").foregroundStyle(.secondary)
            }
            if !answer.footnote.isEmpty { Text(verbatim: answer.footnote).font(.footnote).foregroundStyle(.secondary) }
            Button(intent: OpenPageIntent(answer.page)) {
                Text("Open in the app").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.systemBackground), in: .rect(cornerRadius: 16)) // see SiriZmanimView
        .padding(8)
    }
}

@available(iOS 17.0, *)
enum SiriLimud: String, AppEnum {
    case all = "all"
    case dafYomi = "dafYomi"
    case yerushalmi = "yerushalmi"
    case mishna = "mishna"
    case halacha = "halacha"
    case chafetzChaim = "chafetzChaim"
    case tehilimMonthly = "tehilimMonthly"
    case tehilimWeekly = "tehilimWeekly"
    case rambam = "rambam"
    case rambam3 = "rambam3"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Limud"

    static let caseDisplayRepresentations: [SiriLimud: DisplayRepresentation] = [
        .all: DisplayRepresentation(title: "Daily limudim", synonyms: ["limudim", "daily learning"]),
        .dafYomi: DisplayRepresentation(title: "Daf Yomi", synonyms: ["daf", "daily daf"]),
        .yerushalmi: DisplayRepresentation(title: "Yerushalmi Yomi", synonyms: ["Yerushalmi"]),
        .mishna: DisplayRepresentation(title: "Mishna Yomi", synonyms: ["daily Mishna"]),
        .halacha: DisplayRepresentation(title: "Halacha Yomi", synonyms: ["daily halacha"]),
        .chafetzChaim: DisplayRepresentation(title: "Daily Chafetz Chaim", synonyms: ["Chafetz Chaim"]),
        .tehilimMonthly: DisplayRepresentation(title: "Daily Tehilim", synonyms: ["monthly Tehilim"]),
        .tehilimWeekly: DisplayRepresentation(title: "Weekly Tehilim"),
        .rambam: DisplayRepresentation(title: "Rambam Yomi", synonyms: ["daily Rambam"]),
        .rambam3: DisplayRepresentation(title: "Rambam three chapters")
    ]

    /// How the limudim page's entry begins (LimudimView.limudim).
    var prefix: String {
        switch self {
        case .all: return ""
        case .dafYomi: return "Daf Yomi: ".localized()
        case .yerushalmi: return "Yerushalmi Vilna Yomi: ".localized()
        case .mishna: return "Mishna Yomi: ".localized()
        case .halacha: return "Halacha Yomi: ".localized()
        case .chafetzChaim: return "Daily Chafetz Chaim: ".localized()
        case .tehilimMonthly: return "Daily Tehilim ".localized() + "(Monthly)".localized() + ": "
        case .tehilimWeekly: return "Daily Tehilim ".localized() + "(Weekly)".localized() + ": "
        case .rambam: return "Rambam Yomi: ".localized()
        case .rambam3: return "Rambam Yomi 3 Chapters: ".localized()
        }
    }
}

@available(iOS 17.0, *)
struct GetLimudIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Limudim"
    static let description = IntentDescription("Tells you today's limudim, or one of them.")

    @Parameter(title: "Limud", default: .all)
    var limud: SiriLimud

    static var parameterSummary: some ParameterSummary { Summary("Get \(\.$limud)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        let answer = try await SiriZmanimDay.load().limudim(limud)
        return .result(value: answer.spoken, dialog: "\(answer.spoken)", view: SiriAnswerView(answer: answer))
    }
}

@available(iOS 17.0, *)
struct GetHillulotIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Hillulot"
    static let description = IntentDescription("Tells you today's hillulot.")

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        let answer = try await SiriZmanimDay.load().hillulot()
        return .result(value: answer.spoken, dialog: "\(answer.spoken)", view: SiriAnswerView(answer: answer))
    }
}

@available(iOS 17.0, *)
struct GetMoladIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Molad"
    static let description = IntentDescription("Tells you when the next molad is.")

    func perform() async throws -> some IntentResult & ReturnsValue<Date> & ProvidesDialog & ShowsSnippetView {
        let (date, answer) = try await SiriZmanimDay.load().molad()
        return .result(value: date, dialog: "\(answer.spoken)", view: SiriAnswerView(answer: answer))
    }
}

@available(iOS 17.0, *)
struct GetNetzCountdownIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Netz Countdown"
    static let description = IntentDescription("Tells you how long is left until HaNetz.")

    func perform() async throws -> some IntentResult & ReturnsValue<Date> & ProvidesDialog & ShowsSnippetView {
        let (date, answer) = try await SiriZmanimDay.load().netzCountdown()
        return .result(value: date, dialog: "\(answer.spoken)", view: SiriAnswerView(answer: answer))
    }
}

@available(iOS 17.0, *)
struct GetJerusalemDirectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Jerusalem Direction"
    static let description = IntentDescription("Tells you which way to face for Jerusalem.")

    func perform() async throws -> some IntentResult & ReturnsValue<Double> & ProvidesDialog & ShowsSnippetView {
        let (bearing, answer) = try await SiriZmanimDay.load().jerusalemDirection()
        return .result(value: bearing, dialog: "\(answer.spoken)", view: SiriAnswerView(answer: answer))
    }
}

@available(iOS 17.0, *)
enum SiriDayInfo: String, AppEnum {
    case summary = "summary"
    case hebrewDate = "hebrewDate"
    case parasha = "parasha"
    case haftarah = "haftarah"
    case makam = "makam"
    case omer = "omer"
    case tachanun = "tachanun"
    case hallel = "hallel"
    case birkatHalevana = "birkatHalevana"
    case seasonalPrayers = "seasonalPrayers"
    case tekufa = "tekufa"
    case birkatHachamah = "birkatHachamah"
    case holiday = "holiday"
    case fast = "fast"
    case roshChodesh = "roshChodesh"
    case shaahZemanit = "shaahZemanit"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Information"

    static let caseDisplayRepresentations: [SiriDayInfo: DisplayRepresentation] = [
        .summary: DisplayRepresentation(title: "Day summary", synonyms: ["today", "today's information"]),
        .hebrewDate: DisplayRepresentation(title: "Hebrew date", synonyms: ["Jewish date"]),
        .parasha: DisplayRepresentation(title: "Parasha", synonyms: ["Parsha", "weekly Parasha"]),
        .haftarah: DisplayRepresentation(title: "Haftarah"),
        .makam: DisplayRepresentation(title: "Makam", synonyms: ["Maqam"]),
        .omer: DisplayRepresentation(title: "Day of the Omer", synonyms: ["Omer"]),
        .tachanun: DisplayRepresentation(title: "Tachanun"),
        .hallel: DisplayRepresentation(title: "Hallel"),
        .birkatHalevana: DisplayRepresentation(title: "Time for Birkat HaLevana", synonyms: ["Kiddush Levana"]),
        .seasonalPrayers: DisplayRepresentation(title: "Seasonal prayer changes", synonyms: ["Mashiv Haruach", "Barech Aleinu"]),
        .tekufa: DisplayRepresentation(title: "Next tekufa", synonyms: ["tekufa", "upcoming tekufa", "next tekufah"]),
        .birkatHachamah: DisplayRepresentation(title: "Next Birkat HaChamah", synonyms: ["Birkat HaChamah", "Birkas Hachama", "blessing of the sun"]),
        .holiday: DisplayRepresentation(title: "Next holiday", synonyms: ["next Yom Tov", "next Chag", "upcoming holiday"]),
        .fast: DisplayRepresentation(title: "Next fast", synonyms: ["next Taanit", "next fast day", "upcoming fast"]),
        .roshChodesh: DisplayRepresentation(title: "Next Rosh Chodesh", synonyms: ["Rosh Chodesh", "upcoming Rosh Chodesh"]),
        .shaahZemanit: DisplayRepresentation(title: "Shaah Zemanit", synonyms: ["Shaah Zmanit", "halachic hour", "proportional hour"])
    ]
}

@available(iOS 17.0, *)
struct GetDayInfoIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Day Information"
    static let description = IntentDescription("Tells you today's Hebrew date, parasha, tachanun and more.")

    @Parameter(title: "Information", default: .summary)
    var info: SiriDayInfo

    static var parameterSummary: some ParameterSummary { Summary("Get \(\.$info)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        let answer = try await SiriZmanimDay.load().information(info)
        return .result(value: answer.spoken, dialog: "\(answer.spoken)", view: SiriAnswerView(answer: answer))
    }
}

// MARK: - Working the answers out

@available(iOS 17.0, *)
extension SiriZmanimDay {
    /// The Jewish day now: after sunset, tomorrow's.
    private var currentJewishDay: JewishCalendar {
        now > zmanimCalendar.getSunset() ?? now ? jewishCalendar.tomorrow() : jewishCalendar.copy()
    }

    /// The day whose night it is, or is coming: until dawn, yesterday. Birkat HaLevana's text is about the night after its day.
    private var nightsDay: JewishCalendar {
        now < zmanimCalendar.getAlotHashachar(defaults: defaults) ?? .distantPast ? jewishCalendar.yesterday() : jewishCalendar.copy()
    }

    private var isHebrew: Bool { Locale.isHebrewLocale() }

    private var placeName: String { zmanimCalendar.geoLocation.locationName }

    private func hebrewDate(_ day: JewishCalendar) -> String {
        let formatter = HebrewDateFormatter().withCorrectEnglishMonths()
        formatter.hebrewFormat = isHebrew
        return formatter.format(jewishCalendar: day)
    }

    /// A date and time in a time zone, in full.
    private func text(of date: Date, in timeZone: TimeZone) -> String {
        var style = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day().hour().minute()
        style.timeZone = timeZone
        return date.formatted(style)
    }

    // MARK: Limudim and hillulot

    func limudim(_ limud: SiriLimud) -> SiriAnswer {
        let day = currentJewishDay
        let entries = LimudimView.limudim(on: day, seeMore: limud != .all).filter { $0.title.hasPrefix(limud.prefix) }
        let rows = entries.map { entry -> SiriAnswer.Row in
            // "Daf Yomi: ..." on two lines; "No Yerushalmi Vilna Yomi" has no text
            guard let colon = entry.title.range(of: ": ") else { return .init(text: entry.title) }
            return .init(title: String(entry.title[..<colon.lowerBound]),
                         text: entry.title[colon.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let limudim: [SiriLimud] = limud == .all ? [.dafYomi, .yerushalmi, .mishna, .halacha] : [limud]
        let said = limudim.compactMap { limud -> String? in
            guard let text = spokenText(of: limud, on: day, entries: entries) else { return nil }
            return String(localized: "\(name(of: limud)) is \(text).")
        }
        let spoken: String
        if !said.isEmpty {
            spoken = said.joined(separator: " ")
        } else if entries.isEmpty {
            spoken = String(localized: "There is no \(name(of: limud)) today.")
        } else {
            spoken = String(localized: "Here is today's \(name(of: limud)).")
        }
        return SiriAnswer(spoken: spoken, rows: rows, footnote: hebrewDate(day), page: .limudim)
    }

    private func name(of limud: SiriLimud) -> String {
        SiriLimud.caseDisplayRepresentations[limud].map { String(localized: $0.title) } ?? ""
    }

    /// The limud to read aloud: the page's own text, or in English its name in English letters where there is one.
    private func spokenText(of limud: SiriLimud, on day: JewishCalendar, entries: [ZmanListEntry]) -> String? {
        if !isHebrew {
            func name(_ names: [String], _ index: Int, _ daf: Int) -> String? {
                names.indices.contains(index) ? names[index].replacingOccurrences(of: "_", with: " ") + " \(daf)" : nil
            }
            switch limud {
            case .dafYomi:
                guard let daf = day.getDafYomiBavli() else { return nil }
                return name(LimudimView.masechtotBavli, daf.masechtaNumber, daf.getDaf())
            case .yerushalmi:
                guard let daf = YerushalmiYomiCalculator.getDafYomiYerushalmi(jewishCalendar: day), daf.masechtaNumber < 39 else { return nil }
                return name(LimudimView.masechtotYerushalmi, daf.masechtaNumber, daf.getDaf())
            case .mishna:
                return MishnaYomi().getMishnaYomi(jewishCalendar: day, useHebrewText: false)
            case .halacha:
                guard let segments = HalachaYomi.getDailyLearning(date: day.workingDate), let first = segments.first else { return nil }
                let book = first.bookName == "שו\"ע - או\"ח" ? "Shulchan Aruch, Orach Chaim" : "Kitzur Shulchan Aruch"
                return book + ", siman " + segments.map { String($0.siman) }.formatted(.list(type: .and).locale(Locale(identifier: "en")))
            default: break
            }
        }
        guard let entry = entries.first(where: { $0.title.hasPrefix(limud.prefix) }) else { return nil }
        var text = entry.title.dropFirst(limud.prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: ", ")
        if limud == .tehilimMonthly || limud == .tehilimWeekly { // a range of chapters
            text = text.replacingOccurrences(of: " - ", with: isHebrew ? " עד " : " to ")
        }
        return SiriAnswer.canSay(text) ? text : nil
    }

    func hillulot() -> SiriAnswer {
        let day = currentJewishDay
        let names = LimudimView.hillulot(on: day).map(\.title)
        let spoken: String
        if names.isEmpty {
            spoken = String(localized: "There are no hillulot listed for today.")
        } else if names.count > 5 { // too many to listen to
            spoken = String(localized: "There are \(names.count) hillulot today, among them \(names.prefix(3).formatted(.list(type: .and))).")
        } else {
            spoken = String(localized: "Today's hillulot: \(names.formatted(.list(type: .and))).")
        }
        return SiriAnswer(spoken: spoken, rows: names.map { .init(text: $0) }, footnote: hebrewDate(day), page: .hillulot)
    }

    // MARK: Molad

    private func month(of day: JewishCalendar) -> String {
        let formatter = HebrewDateFormatter().withCorrectEnglishMonths()
        formatter.hebrewFormat = isHebrew
        return formatter.formatMonth(jewishCalendar: day)
    }

    /// The first day of the next Jewish month.
    private var nextMonth: JewishCalendar {
        let day = jewishCalendar.copy(), month = day.getJewishMonth()
        while day.getJewishMonth() == month { day.forward() }
        return day
    }

    /// The next molad, and this month's (the molad page's) beside it.
    func molad() -> (Date, SiriAnswer) {
        let jerusalem = TimeZone(identifier: "Asia/Jerusalem") ?? .current
        func announced(_ day: JewishCalendar) -> String {
            day.calculateMolad()
            let text = String(localized: "\(day.moladHours) hours, \(day.moladMinutes) minutes and \(day.moladChalakim) chalakim")
            return text.replacingOccurrences(of: "\\b1 (hour|minute)s", with: "1 $1", options: .regularExpression)
        }
        let thisMonth = jewishCalendar.copy(), next = thisMonth.getMoladAsDate() > now ? thisMonth : nextMonth
        let date = next.getMoladAsDate()
        let spoken = String(localized: "The molad of \(month(of: next)) is at \(announced(next)). On the clock in Jerusalem, that is \(text(of: date, in: jerusalem)).")
        var rows = [thisMonth, nextMonth].flatMap { day -> [SiriAnswer.Row] in
            [.init(title: String(localized: "Molad of \(month(of: day))"), text: announced(day)),
             .init(title: String(localized: "Jerusalem time"), text: text(of: day.getMoladAsDate(), in: jerusalem))]
        }
        let halevana = nightsDay.getBirchatLevanaStatus()
        if !halevana.isEmpty { rows.append(.init(title: String(localized: "Birkat HaLevana"), text: halevana)) }
        return (date, SiriAnswer(spoken: spoken, rows: rows, footnote: "", page: .molad))
    }

    // MARK: Netz

    func netzCountdown() throws -> (Date, SiriAnswer) {
        let geoLocation = zmanimCalendar.geoLocation
        let kind = SunriseKind(stored: defaults.string(forKey: SunriseKind.defaultsKey))
        let today = LocalDate(date: now, timeZone: geoLocation.timeZone)
        func sunrise(_ date: LocalDate) -> Date? {
            NetzCountdown.day(geoLocation: geoLocation, context: zmanimCalendar.context, date: date, kind: kind, full: false).sunrise
        }
        let todays = sunrise(today)
        // only a coming one: the page's count up after sunrise is for looking at
        guard let next = todays.flatMap({ $0 > now ? $0 : nil }) ?? sunrise(today.plusDays(1)), next > now else { throw SiriZmanError.none }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = next.timeIntervalSince(now) < 600 ? [.minute, .second] : [.hour, .minute]
        let left = formatter.string(from: now, to: next) ?? ""
        let time = next.format(defaults: defaults, timezone: geoLocation.timeZone,
                               secondTreatment: zmanimCalendar.isHaNetzWeatherBased ? .alwaysDisplay : .roundLater)
        var rows = [SiriAnswer.Row(title: String(localized: "Time left"), text: left),
                    SiriAnswer.Row(title: String(localized: "HaNetz"), text: time)]
        if let todays, todays < now {
            rows.append(.init(title: String(localized: "Today's HaNetz"), text: todays.format(defaults: defaults, timezone: geoLocation.timeZone,
                                                                                              secondTreatment: .roundLater)))
        }
        return (next, SiriAnswer(spoken: String(localized: "HaNetz is in \(left), at \(time)."), rows: rows, footnote: placeName, page: .netz))
    }

    // MARK: Jerusalem

    func jerusalemDirection() -> (Double, SiriAnswer) {
        let jerusalem = GeoLocation(locationName: "Jerusalem", latitude: 31.778015, longitude: 35.235413, timeZone: .current)
        let turn = zmanimCalendar.geoLocation.getRhumbLineBearing(location: jerusalem) // the page's line
        let bearing = (turn.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let directions: [LocalizedStringResource] = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
        let direction = String(localized: directions[Int((bearing / 45).rounded()) % 8])
        let degrees = Int(bearing.rounded()) % 360
        return (bearing, SiriAnswer(spoken: String(localized: "Jerusalem is to the \(direction), \(degrees) degrees clockwise from north."),
                                    rows: [.init(title: String(localized: "Jerusalem Direction"), text: "\(degrees)° · \(direction)")],
                                    footnote: placeName, page: .jerusalem))
    }

    // MARK: The day

    func information(_ info: SiriDayInfo) -> SiriAnswer {
        let ownAnswer: SiriAnswer?
        switch info {
        case .tekufa: ownAnswer = nextTekufa()
        case .birkatHachamah: ownAnswer = nextBirkatHachamah()
        case .holiday: ownAnswer = nextHoliday()
        case .fast: ownAnswer = nextFast()
        case .roshChodesh: ownAnswer = nextRoshChodesh()
        case .shaahZemanit: ownAnswer = shaahZemanit()
        default: ownAnswer = nil
        }
        if let ownAnswer { return ownAnswer }
        let day = currentJewishDay
        let infos: [SiriDayInfo] = info == .summary ? [.hebrewDate, .parasha, .omer, .hallel, .tachanun, .birkatHalevana] : [info]
        var rows: [SiriAnswer.Row] = [], said: [String] = []
        for info in infos {
            // the summary leaves out what isn't today
            guard let (text, spoken) = fact(info, on: day, always: infos.count == 1) else { continue }
            rows.append(.init(title: name(of: info), text: text))
            if let spoken { said.append(spoken) }
        }
        if info == .summary {
            let special = day.getSpecialDay(addOmer: false)
            if !special.isEmpty {
                rows.insert(.init(text: special), at: min(1, rows.count))
                if SiriAnswer.canSay(special) { said.insert(String(localized: "It is \(special.replacingOccurrences(of: " / ", with: ", "))."), at: min(1, said.count)) }
            }
        }
        if said.isEmpty { said = [String(localized: "Here is the \(name(of: info)).")] }
        return SiriAnswer(spoken: said.joined(separator: " "), rows: rows, footnote: placeName, page: .zmanim)
    }

    /// The next tekufa, or the one whose time not to drink water isn't over, by the opinion chosen in the settings.
    private func nextTekufa() -> SiriAnswer? {
        var opinion = defaults.integer(forKey: "tekufaOpinion") // 1 Ohr HaChaim, 2 Amudei Horaah, 3 both
        if opinion == 0 { opinion = defaults.bool(forKey: "LuachAmudeiHoraah") ? 2 : 1 }
        let halfHour: TimeInterval = 1800
        let day = jewishCalendar.yesterday() // the tekufa's day is Jerusalem's, which can be another one here
        for _ in 0..<100 {
            defer { day.forward() }
            guard let ohrHachaim = day.getTekufaAsDate(), let amudeiHoraah = day.getTekufaAsDate(shouldMinus21Minutes: true) else { continue }
            let first = opinion == 1 ? ohrHachaim : amudeiHoraah, last = opinion == 2 ? amudeiHoraah : ohrHachaim
            guard last.addingTimeInterval(halfHour) > now else { continue }

            let timeZone = zmanimCalendar.geoLocation.timeZone
            func time(_ date: Date) -> String {
                var style = Date.FormatStyle.dateTime.hour().minute()
                style.timeZone = timeZone
                return date.formatted(style)
            }
            let name = HebrewDateFormatter().formatTekufaName(jewishCalendar: day).replacingOccurrences(of: "Tekufas ", with: "").localized()
            let date = text(of: first, in: timeZone)
            let from = time(first.addingTimeInterval(-halfHour)), until = time(last.addingTimeInterval(halfHour))
            let when = first == last ? String(localized: "The next tekufa, \(name), is on \(date).")
                : String(localized: "The next tekufa, \(name), is on \(date), or at \(time(last)) by another opinion.")
            return SiriAnswer(spoken: when + " " + String(localized: "The custom is not to drink water from \(from) until \(until)."),
                              rows: [.init(title: "Tekufa ".localized() + name, text: first == last ? date : "\(date) / \(time(last))"),
                                     .init(title: String(localized: "Do not drink water"), text: String(localized: "From \(from) until \(until)"))],
                              footnote: placeName, page: .zmanim)
        }
        return nil
    }

    /// "Thursday, January 7", where the place is.
    private func dayText(_ date: Date) -> String {
        var style = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day()
        style.timeZone = zmanimCalendar.geoLocation.timeZone
        return date.formatted(style)
    }

    /// The holiday a day is in, chol hamoed too. Not the minor days (Pesach Sheni, Tu B'Av...), the fasts or the modern holidays.
    private func holidayName(of day: JewishCalendar) -> String? {
        switch day.getYomTovIndex() {
        case JewishCalendar.PESACH, JewishCalendar.CHOL_HAMOED_PESACH: return String(localized: "Pesach")
        case JewishCalendar.CHOL_HAMOED_SUCCOS, JewishCalendar.HOSHANA_RABBA: return String(localized: "Sukkot")
        case JewishCalendar.CHANUKAH: return String(localized: "Chanukah")
        case JewishCalendar.TU_BESHVAT: return String(localized: "Tu BiShvat")
        case JewishCalendar.PURIM: return String(localized: "Purim")
        case JewishCalendar.LAG_BAOMER: return String(localized: "Lag BaOmer")
        default: return day.isYomTovAssurBemelacha() ? Self.yomTovName(of: day) : nil
        }
    }

    /// The next holiday, with the two after it on the card.
    private func nextHoliday() -> SiriAnswer? {
        let day = currentJewishDay, today = holidayName(of: day)
        var last = today, coming: [(name: String, date: Date)] = []
        for _ in 0..<400 where coming.count < 3 {
            day.forward()
            let name = holidayName(of: day)
            if let name, name != last { coming.append((name, day.workingDate)) }
            last = name
        }
        guard let next = coming.first else { return nil }
        var spoken = String(localized: "The next holiday is \(next.name), on \(dayText(next.date)), starting the evening before.")
        if let today { spoken = String(localized: "Today is \(today).") + " " + spoken }
        return SiriAnswer(spoken: spoken, rows: coming.map { .init(title: $0.name, text: dayText($0.date)) }, footnote: "", page: .zmanim)
    }

    private func fastName(of day: JewishCalendar) -> String? {
        switch day.getYomTovIndex() {
        case JewishCalendar.SEVENTEEN_OF_TAMMUZ: return String(localized: "the Seventeenth of Tammuz")
        case JewishCalendar.TISHA_BEAV: return String(localized: "Tisha B'Av")
        case JewishCalendar.FAST_OF_GEDALYAH: return String(localized: "the Fast of Gedalia")
        case JewishCalendar.YOM_KIPPUR: return String(localized: "Yom Kippur")
        case JewishCalendar.TENTH_OF_TEVES: return String(localized: "the Tenth of Tevet")
        case JewishCalendar.FAST_OF_ESTHER: return String(localized: "the Fast of Esther")
        default: return nil
        }
    }

    /// The next fast, or the one that isn't over, with the zemanim list's own times. Yom Kippur's starts at its candle lighting.
    private func nextFast() -> SiriAnswer? {
        func entry(_ types: [ZmanListEntryType], on date: Date) -> ZmanListEntry? {
            let zmanCal = zmanimCalendar.copy(), jCal = jewishCalendar.copy()
            zmanCal.workingDate = date
            jCal.workingDate = date
            return ZmanimFactory.addZmanim(list: [], defaults: defaults, zmanimCalendar: zmanCal, jewishCalendar: jCal, isForWeeklyZmanim: true)
                .first { types.contains($0.type) && $0.zman != nil }
        }
        let day = jewishCalendar.copy()
        for offset in 0...400 {
            guard let date = calendar.date(byAdding: .day, value: offset, to: now),
                  let eve = calendar.date(byAdding: .day, value: -1, to: date) else { return nil }
            day.workingDate = date
            guard let name = fastName(of: day) else { continue }
            let start = entry([.fastStartsNonTishaBavZman], on: date) ?? entry([.fastStartsTishaBavZman, .candlelightingZman], on: eve)
            let end = entry([.fastEndsZman, .shabbatChagEndsZman], on: date)
            if let ends = end?.zman, ends <= now { continue }
            let dayText = dayText(date)
            var rows = [SiriAnswer.Row(title: name.prefix(1).uppercased() + name.dropFirst(), text: dayText)]
            guard let start, let end, let starts = start.zman else { // no times this far north
                return SiriAnswer(spoken: String(localized: "The next fast is \(name), on \(dayText)."), rows: rows, footnote: placeName, page: .zmanim)
            }
            let startsEveningBefore = calendar.isDate(starts, inSameDayAs: eve)
            rows.append(.init(title: String(localized: "Fast starts"), text: startsEveningBefore ? "\(self.dayText(starts)) · \(time(of: start))" : time(of: start)))
            rows.append(.init(title: String(localized: "Fast ends"), text: time(of: end)))
            let spoken: String
            if starts <= now {
                spoken = startsEveningBefore && !calendar.isDate(date, inSameDayAs: now)
                    ? String(localized: "The current fast, \(name), ends tomorrow at \(time(of: end)).")
                    : String(localized: "The current fast, \(name), ends at \(time(of: end)).")
            } else if startsEveningBefore {
                spoken = String(localized: "The next fast is \(name), on \(dayText). It starts the evening before at \(time(of: start)) and ends at \(time(of: end)).")
            } else {
                spoken = String(localized: "The next fast is \(name), on \(dayText), from \(time(of: start)) until \(time(of: end)).")
            }
            return SiriAnswer(spoken: spoken, rows: rows, footnote: placeName, page: .zmanim)
        }
        return nil
    }

    private func nextRoshChodesh() -> SiriAnswer? {
        let day = currentJewishDay
        /// The month whose Rosh Chodesh a day is: on the 30th, the next one's.
        func monthName() -> String { month(of: day.getJewishDayOfMonth() == 30 ? day.tomorrow() : day) }
        var today = ""
        if day.isRoshChodesh() {
            today = (day.getJewishDayOfMonth() == 30 ? String(localized: "Rosh Chodesh \(monthName()) is today and tomorrow.")
                     : String(localized: "Today is Rosh Chodesh \(monthName()).")) + " "
            while day.isRoshChodesh() { day.forward() }
        }
        for _ in 0..<70 where !day.isRoshChodesh() { day.forward() } // from Elul to Cheshvan
        guard day.isRoshChodesh() else { return nil }
        let name = monthName(), first = dayText(day.workingDate)
        let second = day.getJewishDayOfMonth() == 30 ? dayText(day.tomorrow().workingDate) : nil
        let spoken = second.map { String(localized: "The next Rosh Chodesh is \(name), on \(first) and \($0).") }
            ?? String(localized: "The next Rosh Chodesh is \(name), on \(first).")
        return SiriAnswer(spoken: today + spoken, rows: [SiriAnswer.Row(title: String(localized: "Rosh Chodesh \(name)"), text: first)] + (second.map { [.init(text: $0)] } ?? []),
                          footnote: "", page: .zmanim)
    }

    /// Today's, as at the end of the zemanim list.
    private func shaahZemanit() -> SiriAnswer? {
        let usesAmudeiHoraah = defaults.bool(forKey: "LuachAmudeiHoraah")
        let gra = zmanimCalendar.getShaahZmanisGRA()
        let mga = usesAmudeiHoraah
            ? zmanimCalendar.getTemporalHour(startOfDay: zmanimCalendar.getAlosAmudeiHoraah(), endOfDay: zmanimCalendar.getTzais72ZmanisAmudeiHoraah())
            : zmanimCalendar.getShaahZmanis72MinutesZmanis()
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.hour, .minute, .second]
        guard let gra, let mga, gra.isFinite, mga.isFinite, let graText = formatter.string(from: gra), let mgaText = formatter.string(from: mga) else { return nil }
        func title(_ key: String) -> String { key.localized().trimmingCharacters(in: [":", " "]) }
        return SiriAnswer(spoken: String(localized: "A shaah zemanit today is \(graText) according to the Gra, and \(mgaText) according to the Magen Avraham."),
                          rows: [.init(title: title("Shaah Zemanit GR\"A: "), text: graText),
                                 .init(title: title(usesAmudeiHoraah ? "Shaah Zemanit MG\"A (A\"H): " : "Shaah Zemanit MG\"A (O\"H): "), text: mgaText)],
                          footnote: placeName, page: .zmanim)
    }

    /// The next Birkat HaChamah: today's until its latest time (the list's), else the one that comes 28 years after the last.
    private func nextBirkatHachamah() -> SiriAnswer? {
        let timeZone = zmanimCalendar.geoLocation.timeZone
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        // noon: whatever the place, the date is this one there
        guard var date = gregorian.date(from: DateComponents(year: 2009, month: 4, day: 8, hour: 12)) else { return nil }
        let zmanCal = zmanimCalendar.copy(), day = jewishCalendar.copy()
        var latest: Date?
        while true {
            if gregorian.isDate(date, inSameDayAs: now) {
                zmanCal.workingDate = date
                latest = zmanCal.getSofZmanShmaGRA()
                if latest.map({ $0 > now }) ?? true { break }
            } else if date > now {
                break
            }
            guard let next = gregorian.date(byAdding: .day, value: 10227, to: date) else { return nil } // 28 years of 365.25 days
            date = next
        }
        day.workingDate = date
        var style = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day().year()
        style.timeZone = timeZone
        let text = date.formatted(style), hebrew = hebrewDate(day)
        var rows = [SiriAnswer.Row(title: name(of: .birkatHachamah), text: text), .init(title: name(of: .hebrewDate), text: hebrew)]
        let spoken: String
        if gregorian.isDate(date, inSameDayAs: now) {
            if let latest {
                let time = latest.format(defaults: defaults, timezone: timeZone, secondTreatment: .roundEarlier)
                rows.append(.init(title: String(localized: "Latest time"), text: time))
                spoken = String(localized: "Birkat HaChamah is said today, until \(time).")
            } else {
                spoken = String(localized: "Birkat HaChamah is said today.")
            }
        } else {
            spoken = String(localized: "The next Birkat HaChamah is on \(text), \(hebrew). It is said once in 28 years.")
        }
        return SiriAnswer(spoken: spoken, rows: rows, footnote: "", page: .zmanim)
    }

    private func name(of info: SiriDayInfo) -> String {
        SiriDayInfo.caseDisplayRepresentations[info].map { String(localized: $0.title) } ?? ""
    }

    /// What is shown, and what is said (nil if it is only in Hebrew letters). nil if there is nothing to tell, unless `always`.
    private func fact(_ info: SiriDayInfo, on day: JewishCalendar, always: Bool) -> (String, String?)? {
        func told(_ text: String) -> (String, String?) {
            (text, SiriAnswer.canSay(text) ? String(localized: "\(name(of: info)): \(text).") : nil)
        }
        /// A sentence of its own, told only when it was what was asked.
        func answer(_ text: String) -> (String, String?)? { always ? (text, text + ".") : nil }
        switch info {
        case .summary, .tekufa, .birkatHachamah, .holiday, .fast, .roshChodesh, .shaahZemanit: return nil
        case .hebrewDate:
            let date = hebrewDate(day)
            return (date, String(localized: "The Hebrew date is \(date)."))
        case .parasha:
            let parasha = day.getThisWeeksParasha()
            guard parasha != "No Weekly Parasha".localized() else { return answer(parasha) }
            let spoken = isHebrew ? parasha.replacingOccurrences(of: " / ", with: ", ") : spokenParasha(of: day)
            return (parasha, String(localized: "This week's parasha is \(spoken)."))
        case .haftarah:
            let haftarah = day.getThisWeeksHaftara()
            return told("\(haftarah.text) (\(haftarah.source))")
        case .makam:
            let makam = makam(of: day)
            return makam.isEmpty ? (always ? told(String(localized: "None listed")) : nil) : told(makam)
        case .omer:
            let count = day.getDayOfOmer()
            guard count > 0 else { return answer(String(localized: "It isn't the Omer now")) }
            let text = String(localized: "Day \(count)")
            return (text, String(localized: "It is day \(count) of the Omer."))
        case .hallel:
            let hallel = day.getHallelOrChatziHallel()
            guard !hallel.isEmpty else { return answer(String(localized: "Hallel isn't said today")) }
            return (hallel, hallel == "הלל שלם" ? String(localized: "Full Hallel is said.") : String(localized: "Half Hallel is said."))
        case .tachanun:
            let tachanun = day.getTachanun()
            // on Shabbat the list has only the word
            return (tachanun, tachanun == "צדקתך" ? String(localized: "Tzidkatcha is said in place of Tachanun.")
                    : SiriAnswer.canSay(tachanun) ? tachanun + "." : nil)
        case .birkatHalevana:
            let status = nightsDay.getBirchatLevanaStatus()
            guard !status.isEmpty else { return answer(String(localized: "It isn't the time for Birkat HaLevana now")) }
            // "last night" said aloud could be yesterday's
            return (status, status == "Last night for Birkat Halevana" ? "Tonight is the last night for Birkat HaLevana." : status + ".")
        case .seasonalPrayers:
            let changes = day.getSeasonalPrayerChanges()
            if isHebrew { return told(changes) }
            let names = [("משיב הרוח", "Mashiv HaRuach"), ("מוריד הטל", "Morid HaTal"), ("ברך עלינו", "Barech Alenu"), ("ברכנו", "Barechenu"),
                         ("במוסף", "from Mussaf,"), ("בערבית", "from Arvit,"), (" / ", " and ")]
            return (changes, "We say " + names.reduce(changes) { $0.replacingOccurrences(of: $1.0, with: $1.1) } + ".")
        }
    }

    /// The parasha in English letters, in the app's pronunciation (KosherSwift's names are Ashkenazi).
    private func spokenParasha(of day: JewishCalendar) -> String {
        let shabbat = day.copy()
        while shabbat.getDayOfWeek() != 7 { shabbat.forward() }
        let formatter = HebrewDateFormatter()
        let names = ["Bereshis": "Bereshit", "Toldos": "Toledot", "Shemos": "Shemot", "Yisro": "Yitro", "Sisa": "Tisa", "Mos": "Mot",
                     "Bechukosai": "Bechukotai", "Beha'aloscha": "Beha'alotecha", "Chukas": "Chukat", "Matos": "Matot",
                     "Vaeschanan": "Vaetchanan", "Seitzei": "Tetze", "Savo": "Tavo", "Vezos": "Vezot", "Habracha": "HaBeracha"]
        return [formatter.formatParshah(parsha: shabbat.getParshah()), formatter.formatSpecialParshah(jewishCalendar: shabbat)]
            .filter { !$0.isEmpty }
            .map { $0.split(separator: " ").map { names[String($0)] ?? String($0) }.joined(separator: " ") }
            .joined(separator: ", ")
    }

    private func makam(of day: JewishCalendar) -> String {
        let shabbat = day.copy()
        while shabbat.getDayOfWeek() != 7 { shabbat.forward() }
        let text = ZmanimView.makamText(on: shabbat) // "Makam: ..."
        return text.range(of: ": ").map { String(text[$0.upperBound...]) } ?? text
    }
}

// MARK: - What can be said

@available(iOS 17.0, *)
struct ZmanimShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: GetZmanIntent(),
                    phrases: ["When is \(\.$zman) in \(.applicationName)",
                              "What time is \(\.$zman) in \(.applicationName)",
                              "Ask \(.applicationName) when is \(\.$zman)",
                              "Get a zman from \(.applicationName)"],
                    shortTitle: "Get Zman", systemImageName: "clock")
        AppShortcut(intent: GetNextZmanIntent(),
                    phrases: ["What's the next zman in \(.applicationName)",
                              "Next zman in \(.applicationName)",
                              "Ask \(.applicationName) what's next"],
                    shortTitle: "Next Zman", systemImageName: "alarm")
        AppShortcut(intent: OpenPageIntent(),
                    phrases: ["Open \(\.$page) in \(.applicationName)",
                              "Show \(\.$page) in \(.applicationName)",
                              "Open a page in \(.applicationName)"],
                    shortTitle: "Open Page", systemImageName: "arrow.up.forward.app")
        AppShortcut(intent: OpenPrayerIntent(),
                    phrases: ["Open \(\.$prayer) in \(.applicationName)",
                              "Pray \(\.$prayer) with \(.applicationName)",
                              "Open a prayer in \(.applicationName)"],
                    shortTitle: "Open Prayer", systemImageName: "book")
        AppShortcut(intent: GetLimudIntent(),
                    phrases: ["What are today's limudim in \(.applicationName)",
                              "What is today's \(\.$limud) in \(.applicationName)",
                              "What should I learn today in \(.applicationName)"],
                    shortTitle: "Today's Limudim", systemImageName: "text.book.closed")
        AppShortcut(intent: GetHillulotIntent(),
                    phrases: ["Whose hillula is today in \(.applicationName)",
                              "What are today's hillulot in \(.applicationName)"],
                    shortTitle: "Today's Hillulot", systemImageName: "flame")
        AppShortcut(intent: GetMoladIntent(),
                    phrases: ["When is the molad in \(.applicationName)",
                              "What is the next molad in \(.applicationName)"],
                    shortTitle: "Molad", systemImageName: "moon")
        AppShortcut(intent: GetNetzCountdownIntent(),
                    phrases: ["How long until netz in \(.applicationName)",
                              "How long until sunrise in \(.applicationName)"],
                    shortTitle: "Netz Countdown", systemImageName: "sunrise")
        AppShortcut(intent: GetJerusalemDirectionIntent(),
                    phrases: ["Which way is Jerusalem in \(.applicationName)",
                              "Which direction do I pray in \(.applicationName)"],
                    shortTitle: "Jerusalem Direction", systemImageName: "location.north.line")
        AppShortcut(intent: GetDayInfoIntent(),
                    phrases: ["What is today in \(.applicationName)",
                              "What is the \(\.$info) in \(.applicationName)",
                              "When is the \(\.$info) in \(.applicationName)",
                              "Tell me about today in \(.applicationName)"],
                    shortTitle: "Today", systemImageName: "calendar")
    }
}
