//
//  OpenIntents.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Opening a page or a prayer from outside the app: Siri and Shortcuts (SiriFeatures.swift), the widgets, and the buttons for
//  Control Center, the Lock Screen and the Action button (OpenControls.swift). In the app and in the widgets' extension.
//
//  Saved shortcuts and buttons hold the enums' raw values and the intents' names: never change one.
//

import AppIntents

/// A page that can be opened from outside the app's own screens (Siri and Control Center, see SiriPage; a widget).
enum AppPage: Equatable {
    case limudim, zmanim, netz, molad, jerusalemDirection, horizon, location, elevation, settings
    /// The siddur's list, or one of its prayers, by the name `GlobalStruct.chosenPrayer` has for it.
    case siddur(prayer: String?)

    /// Set by the app at launch. The buttons' actions are in the widgets' code too, but iOS runs them in the app.
    @MainActor static var open: ((AppPage) -> Void)?

    /// The page a widget opens (WidgetPage, in the widgets' extension).
    init?(widgetURL url: URL) {
        guard url.scheme == "zemanehyosef" else { return nil }
        switch url.host {
        case "limudim": self = .limudim
        case "omer": self = .siddur(prayer: "Sefirat HaOmer")
        case "zmanim": self = .zmanim
        default: return nil
        }
    }
}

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
        AppPage.open?(page.page)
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
        AppPage.open?(.siddur(prayer: prayer.siddurName))
        return .result()
    }
}

// MARK: - The buttons' actions (OpenControls.swift)

/// Like OpenPageIntent, but an OpenIntent, with which iOS shows the app at once. Its parameter has to be called `target`, and with
/// that Siri's phrases for a page and for a prayer would be the same, so Siri keeps its own two.
@available(iOS 18.0, *)
struct OpenPageControlIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Page"
    static let isDiscoverable = false

    @Parameter(title: "Page")
    var target: SiriPage

    init() {}
    init(_ page: SiriPage) { target = page }

    @MainActor
    func perform() async throws -> some IntentResult {
        AppPage.open?(target.page)
        return .result()
    }
}

@available(iOS 18.0, *)
struct OpenPrayerControlIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Prayer"
    static let isDiscoverable = false

    @Parameter(title: "Prayer")
    var target: SiriPrayer

    init() {}
    init(_ prayer: SiriPrayer) { target = prayer }

    @MainActor
    func perform() async throws -> some IntentResult {
        AppPage.open?(.siddur(prayer: target.siddurName))
        return .result()
    }
}
