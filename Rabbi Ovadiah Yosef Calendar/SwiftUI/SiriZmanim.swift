//
//  SiriZmanim.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  What Siri, Spotlight and the Shortcuts app can ask: when a zman is, and which is next. The times are the zemanim list's own
//  (ZmanimFactory), with the user's settings, for the chosen place or the last one the phone was found at; the app isn't opened.
//  Everything else that can be asked for, and the phrases, are in SiriFeatures.swift.
//
//  iOS 17: before it a zman can't have other names, and people (and Siri) say and spell these in many ways.
//

import AppIntents
import SwiftUI
import KosherSwift
import ROYZmanimKit

/// A zman that can be asked for. Saved shortcuts hold the raw values: never change one.
@available(iOS 17.0, *)
enum SiriZman: String, AppEnum {
    case alot = "alot"
    case tallit = "tallit"
    case netz = "netz"
    case shema = "shema"
    case berachotShema = "berachotShema"
    case eatChametz = "eatChametz"
    case burnChametz = "burnChametz"
    case chatzot = "chatzot"
    case minchaGedola = "minchaGedola"
    case minchaKetana = "minchaKetana"
    case plag = "plag"
    case candleLighting = "candleLighting"
    case candleLightingShabbat = "candleLightingShabbat"
    case candleLightingYomTov = "candleLightingYomTov"
    case shekia = "shekia"
    case tzet = "tzet"
    case tzetStringent = "tzetStringent"
    case fastStarts = "fastStarts"
    case fastEnds = "fastEnds"
    case shabbatEnds = "shabbatEnds"
    case rabbenuTam = "rabbenuTam"
    case chatzotLayla = "chatzotLayla"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Zman"

    /// The first name is the one shown; the others are ways to say it.
    static let caseDisplayRepresentations: [SiriZman: DisplayRepresentation] = [
        .alot: DisplayRepresentation(title: "Alot HaShachar", synonyms: ["dawn", "Alos Hashachar", "Alot"]),
        .tallit: DisplayRepresentation(title: "Earliest Tallit and Tefillin", synonyms: ["Misheyakir", "earliest tallit", "earliest tefillin"]),
        .netz: DisplayRepresentation(title: "HaNetz", synonyms: ["sunrise", "Netz", "Hanetz Hachama"]),
        .shema: DisplayRepresentation(title: "Latest Shema", synonyms: ["Sof Zman Shema", "Shema", "Krias Shema"]),
        .berachotShema: DisplayRepresentation(title: "Latest Berachot Shema", synonyms: ["Berachot Shema", "Sof Zman Tefila", "latest Shacharit"]),
        .eatChametz: DisplayRepresentation(title: "Latest time to eat chametz", synonyms: ["Achilat Chametz"]),
        .burnChametz: DisplayRepresentation(title: "Latest time to burn chametz", synonyms: ["Biur Chametz"]),
        .chatzot: DisplayRepresentation(title: "Chatzot", synonyms: ["midday", "Chatzos", "Chatzot Hayom"]),
        .minchaGedola: DisplayRepresentation(title: "Mincha Gedola", synonyms: ["earliest Mincha"]),
        .minchaKetana: DisplayRepresentation(title: "Mincha Ketana"),
        .plag: DisplayRepresentation(title: "Pelag HaMincha", synonyms: ["Plag", "Pelag", "Plag Hamincha"]),
        .candleLighting: DisplayRepresentation(title: "Candle lighting", synonyms: ["Hadlakat Nerot", "candles"]),
        .candleLightingShabbat: DisplayRepresentation(title: "Candle lighting for Shabbat", synonyms: ["Shabbat candle lighting", "candle lighting on Friday", "start of Shabbat"]),
        .candleLightingYomTov: DisplayRepresentation(title: "Candle lighting for Yom Tov", synonyms: ["Yom Tov candle lighting", "candle lighting for the holiday", "candle lighting for Chag", "start of Yom Tov"]),
        .shekia: DisplayRepresentation(title: "Shekia", synonyms: ["sunset", "Shkiah"]),
        .tzet: DisplayRepresentation(title: "Tzet HaKochavim", synonyms: ["nightfall", "Tzet", "Tzeit Hakochavim", "Tzais", "when the stars come out"]),
        .tzetStringent: DisplayRepresentation(title: "Stringent Tzet HaKochavim", synonyms: ["Tzet Lechumra", "stringent nightfall"]),
        .fastStarts: DisplayRepresentation(title: "Start of the fast", synonyms: ["fast starting"]),
        .fastEnds: DisplayRepresentation(title: "End of the fast", synonyms: ["fast ending"]),
        .shabbatEnds: DisplayRepresentation(title: "End of Shabbat or Chag", synonyms: ["end of Shabbat", "Motzei Shabbat", "Havdalah", "end of Chag"]),
        .rabbenuTam: DisplayRepresentation(title: "Rabbenu Tam"),
        .chatzotLayla: DisplayRepresentation(title: "Chatzot HaLayla", synonyms: ["midnight", "Chatzos Halayla"])
    ]

    /// Its entries in the zemanim list; two where there are two opinions, and both are told.
    var types: [ZmanListEntryType] {
        switch self {
        case .alot: return [.alotHashacharZman]
        case .tallit: return [.misheyakir60Zman]
        case .netz: return [.hanetzZman]
        case .shema: return [.sofZmanShmaMGAZman, .sofZmanShmaGRAZman]
        case .berachotShema: return [.sofZmanBerachotShmaZman]
        case .eatChametz: return [.sofZmanAchilatChametzZman]
        case .burnChametz: return [.sofZmanBiurChametzZman]
        case .chatzot: return [.chatzotZman]
        case .minchaGedola: return [.minchaGedolahZman]
        case .minchaKetana: return [.minchaKetanaZman]
        case .plag: return [.plagHaminchaHBZman, .plagHaminchaYYZman]
        case .candleLighting, .candleLightingShabbat, .candleLightingYomTov: return [.candlelightingZman]
        case .shekia: return [.sunsetZman]
        case .tzet: return [.tzetHakokhavimZman]
        case .tzetStringent: return [.tzetHakokhavimLChumraZman]
        case .fastStarts: return [.fastStartsNonTishaBavZman, .fastStartsTishaBavZman]
        case .fastEnds: return [.fastEndsZman]
        case .shabbatEnds: return [.shabbatChagEndsZman]
        case .rabbenuTam: return [.rabbenuTamZman]
        case .chatzotLayla: return [.chatzotLaylaZman]
        }
    }

    /// The name to say for an entry. Not its title: that may be in Hebrew letters or have marks Siri can't read aloud.
    static func name(of entry: ZmanListEntry) -> LocalizedStringResource {
        switch entry.type {
        case .sofZmanShmaMGAZman: return "Latest Shema according to the Magen Avraham"
        case .sofZmanShmaGRAZman: return "Latest Shema according to the Gra"
        case .plagHaminchaHBZman: return "Pelag HaMincha according to Halacha Berura"
        case .plagHaminchaYYZman: return "Pelag HaMincha according to Yalkut Yosef"
        default:
            guard let zman = allCases.first(where: { $0.types.contains(entry.type) }),
                  let name = caseDisplayRepresentations[zman]?.title else { return "\(entry.title)" }
            return name
        }
    }
}

// MARK: - The questions

@available(iOS 17.0, *)
struct GetZmanIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Zman"
    static let description = IntentDescription("Tells you when a zman is, for the location set in the app.")

    @Parameter(title: "Zman")
    var zman: SiriZman

    static var parameterSummary: some ParameterSummary { Summary("Get the time of \(\.$zman)") }

    func perform() async throws -> some IntentResult & ReturnsValue<Date> & ProvidesDialog & ShowsSnippetView {
        let day = try await SiriZmanimDay.load()
        let found = try day.next(zman)
        return .result(value: found.zmanim[0].zman ?? day.now, dialog: IntentDialog(day.sentence(for: found)),
                       view: SiriZmanimView(day: day, zmanim: found.zmanim, occasions: found.occasions))
    }
}

@available(iOS 17.0, *)
struct GetNextZmanIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Next Zman"
    static let description = IntentDescription("Tells you which zman is next, for the location set in the app.")

    func perform() async throws -> some IntentResult & ReturnsValue<Date> & ProvidesDialog & ShowsSnippetView {
        let day = try await SiriZmanimDay.load()
        guard let next = ZmanimFactory.upcomingZmanim(after: day.now, count: 1, defaults: day.defaults, zmanimCalendar: day.zmanimCalendar,
                                                      jewishCalendar: day.jewishCalendar).first, let zman = next.zman else { throw SiriZmanError.none }
        return .result(value: zman, dialog: "The next zman is \(SiriZman.name(of: next)), at \(day.time(of: next)).",
                       view: SiriZmanimView(day: day, zmanim: [next]))
    }
}

@available(iOS 17.0, *)
enum SiriZmanError: Error, CustomLocalizedStringResourceConvertible {
    case noPlace, none
    case notSoon(LocalizedStringResource)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noPlace: return "Open the app and choose a location first."
        case .none: return "That time can't be calculated for your location."
        case .notSoon(let name): return "\(name) isn't in the coming week."
        }
    }
}

// MARK: - The answers

/// The place and the calendars an answer is worked out with.
@available(iOS 17.0, *)
struct SiriZmanimDay {
    let now = Date()
    let defaults: UserDefaults
    let zmanimCalendar: ROYZmanimCalendar
    let jewishCalendar: JewishCalendar

    /// How long someone waits for newer weather before the stored data are used.
    private static let loadTimeout: TimeInterval = 4

    static func load() async throws -> SiriZmanimDay {
        let defaults = UserDefaults.getMyUserDefaults()
        guard defaults.bool(forKey: "isSetup"), let place = KnownPlace.saved(in: defaults) else { throw SiriZmanError.noPlace }
        let geoLocation = AppLaunch.geoLocation(of: place, defaults)
        let calendar = await withCheckedContinuation { continuation in
            ROYZmanim.calendarAfterLoading(geoLocation: geoLocation, defaults: defaults, timeout: loadTimeout) { continuation.resume(returning: $0) }
        }
        return SiriZmanimDay(defaults: defaults, zmanimCalendar: calendar,
                             jewishCalendar: JewishCalendar(workingDate: Date(), timezone: geoLocation.timeZone,
                                                            inIsrael: defaults.bool(forKey: "inIsrael"), useModernHolidays: true))
    }

    struct Found {
        var zmanim: [ZmanListEntry]
        /// Today's, when it has passed.
        var passedToday: ZmanListEntry?
        /// For candle lighting: what each is for ("Shabbat", "Pesach").
        var occasions: [String] = []
    }

    /// The next time of a zman, up to a week away (the end of Shabbat).
    func next(_ zman: SiriZman) throws -> Found {
        if zman.types == [.candlelightingZman] { return try nextCandleLighting(zman) }
        let zmanCal = zmanimCalendar.copy(), jCal = jewishCalendar.copy()
        var passedToday: ZmanListEntry?
        // last night's chatzot may be after 12 AM
        for offset in (zman == .chatzotLayla ? -1 : 0)...7 {
            let day = calendar.date(byAdding: .day, value: offset, to: now) ?? now.addingTimeInterval(Double(offset) * 86400)
            zmanCal.workingDate = day
            jCal.workingDate = day
            // for the weekly list: without tomorrow's end of Shabbat
            let entries = ZmanimFactory.addZmanim(list: [], defaults: defaults, zmanimCalendar: zmanCal, jewishCalendar: jCal, isForWeeklyZmanim: true)
                .filter { zman.types.contains($0.type) && $0.zman != nil }
                .filter { $0.type != .hanetzZman || $0.desc == "Sunrise" } // not the other sunrises that can be listed
            let coming = entries.filter { $0.zman! > now }
            if !coming.isEmpty { return Found(zmanim: coming, passedToday: passedToday) }
            if offset == 0 { passedToday = entries.last }
        }
        throw SiriZmanError.notSoon(SiriZman.caseDisplayRepresentations[zman]?.title ?? "Zman")
    }

    /// The next candle lighting, for Shabbat, for Yom Tov or for either; for a Yom Tov of two days, both nights'.
    private func nextCandleLighting(_ zman: SiriZman) throws -> Found {
        let zmanCal = zmanimCalendar.copy(), jCal = jewishCalendar.copy()
        var found = Found(zmanim: [])
        for offset in 0...400 {
            let day = calendar.date(byAdding: .day, value: offset, to: now) ?? now.addingTimeInterval(Double(offset) * 86400)
            jCal.workingDate = day
            let isForShabbat = zman != .candleLightingYomTov && jCal.getDayOfWeek() == 6
            let isForYomTov = zman != .candleLightingShabbat && (jCal.isErevYomTov() || jCal.isErevYomTovSheni())
            guard isForShabbat || isForYomTov else {
                if found.zmanim.isEmpty { continue } else { break }
            }
            zmanCal.workingDate = day
            guard let entry = ZmanimFactory.addZmanim(list: [], defaults: defaults, zmanimCalendar: zmanCal, jewishCalendar: jCal.copy(), isForWeeklyZmanim: true)
                .first(where: { $0.type == .candlelightingZman }), let time = entry.zman, time > now else { continue }
            let shabbat = String(localized: "Shabbat"), yomTov = isForYomTov ? Self.yomTovName(of: jCal.tomorrow()) : ""
            found.zmanim.append(entry)
            found.occasions.append(!isForYomTov ? shabbat : !isForShabbat ? yomTov : String(localized: "\(shabbat) and \(yomTov)"))
            if zman != .candleLightingYomTov { break }
        }
        guard !found.zmanim.isEmpty else { throw SiriZmanError.none }
        return found
    }

    static func yomTovName(of day: JewishCalendar) -> String {
        switch day.getYomTovIndex() {
        case JewishCalendar.PESACH:
            guard day.getJewishDayOfMonth() > 20 else { return String(localized: "Pesach") }
            return day.getInIsrael() ? String(localized: "the last day of Pesach") : String(localized: "the last days of Pesach")
        case JewishCalendar.SHAVUOS: return String(localized: "Shavuot")
        case JewishCalendar.ROSH_HASHANA: return String(localized: "Rosh Hashana")
        case JewishCalendar.YOM_KIPPUR: return String(localized: "Yom Kippur")
        case JewishCalendar.SUCCOS: return String(localized: "Sukkot")
        case JewishCalendar.SHEMINI_ATZERES where !day.getInIsrael(): return String(localized: "Shemini Atzeret")
        case JewishCalendar.SHEMINI_ATZERES, JewishCalendar.SIMCHAS_TORAH: return String(localized: "Simchat Torah")
        default: return String(localized: "Yom Tov")
        }
    }

    func sentence(for found: Found) -> LocalizedStringResource {
        let first = found.zmanim[0]
        if let occasion = found.occasions.first {
            let sentence = sentence(for: first, name: "Candle lighting for \(occasion)")
            guard found.zmanim.count > 1 else { return sentence }
            let second = found.zmanim[1]
            guard found.occasions[1] == occasion else {
                return "\(sentence) \(self.sentence(for: second, name: "Candle lighting for \(found.occasions[1])"))"
            }
            return "\(sentence) For the second night, it is at \(time(of: second)) on \(dayText(of: second))."
        }
        if found.zmanim.count > 1 {
            return "\(sentence(for: first)) \(sentence(for: found.zmanim[1]))"
        }
        if let passed = found.passedToday, passed.type == first.type, isTomorrow(first) {
            return "\(SiriZman.name(of: first)) was at \(time(of: passed)) today. Tomorrow it is at \(time(of: first))."
        }
        return sentence(for: first)
    }

    private func sentence(for entry: ZmanListEntry, name occasion: LocalizedStringResource? = nil) -> LocalizedStringResource {
        let name = occasion ?? SiriZman.name(of: entry), time = time(of: entry), date = entry.zman ?? now
        if calendar.isDate(date, inSameDayAs: now) { return "\(name) is at \(time) today." }
        if isTomorrow(entry) { return "\(name) is at \(time) tomorrow." }
        return "\(name) is at \(time) on \(dayText(of: entry))."
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zmanimCalendar.geoLocation.timeZone
        return calendar
    }

    private func isTomorrow(_ entry: ZmanListEntry) -> Bool {
        guard let date = entry.zman, let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) else { return false }
        return calendar.isDate(date, inSameDayAs: tomorrow)
    }

    /// As the zemanim list shows it.
    func time(of entry: ZmanListEntry) -> String {
        (entry.zman ?? now).format(defaults: defaults, timezone: zmanimCalendar.geoLocation.timeZone, secondTreatment: entry.secondTreatment)
    }

    func dayText(of entry: ZmanListEntry) -> String {
        var style = Date.FormatStyle.dateTime.weekday(.wide).month().day()
        style.timeZone = zmanimCalendar.geoLocation.timeZone
        return (entry.zman ?? now).formatted(style)
    }
}

/// What is shown with the answer: the times, and the place they are for.
@available(iOS 17.0, *)
struct SiriZmanimView: View {
    let day: SiriZmanimDay
    let zmanim: [ZmanListEntry]
    /// See SiriZmanimDay.Found.
    var occasions: [String] = []

    private var place: String { day.zmanimCalendar.geoLocation.locationName }
    /// The nights of a Yom Tov: each with its own date.
    private var areOnTwoDays: Bool { occasions.count > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(zmanim.enumerated()), id: \.element.zman) { index, entry in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading) {
                        if occasions.indices.contains(index) {
                            Text("Candle lighting for \(occasions[index])")
                        } else {
                            Text(SiriZman.name(of: entry))
                        }
                        if areOnTwoDays { Text(verbatim: day.dayText(of: entry)).font(.footnote).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Text(day.time(of: entry)).font(.title2.bold()).monospacedDigit()
                }
            }
            Text(verbatim: areOnTwoDays ? place : day.dayText(of: zmanim[0]) + " · " + place)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
        // its own: Spotlight can draw this in light mode on a dark card, where black text couldn't be read
        .background(Color(.systemBackground), in: .rect(cornerRadius: 16))
        .padding(8)
    }
}
