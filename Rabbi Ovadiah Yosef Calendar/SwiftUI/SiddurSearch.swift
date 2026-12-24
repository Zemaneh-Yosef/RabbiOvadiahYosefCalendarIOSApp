//
//  SiddurSearch.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  The siddur's prayers in the iPhone's search (Spotlight), by their English and Hebrew names. A result opens its prayer.
//

import AppIntents
import CoreSpotlight

@available(iOS 17.0, *)
enum SiddurSearch {
    private static let domain = "siddur"
    private static let indexedKey = "siddurSearchIndexed"

    /// Adds the prayers, once for each version of the app and language.
    static func updateIfNeeded() {
        let defaults = UserDefaults.getMyUserDefaults()
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let state = [build, Bundle.main.preferredLocalizations.first ?? "", Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""].joined(separator: "/")
        guard CSSearchableIndex.isIndexingAvailable(), defaults.string(forKey: indexedKey) != state else { return }
        let index = CSSearchableIndex.default()
        // the number of names differs between languages, so the old ones are taken out first
        index.deleteSearchableItems(withDomainIdentifiers: [domain]) { error in
            guard error == nil else { return }
            index.indexSearchableItems(SiriPrayer.allCases.flatMap(items)) { error in
                if error == nil { defaults.set(state, forKey: indexedKey) }
            }
        }
    }

    /// One for each name of the prayer: the search screen only shows a result whose title has the words that were typed.
    private static func items(for prayer: SiriPrayer) -> [CSSearchableItem] {
        guard let names = SiriPrayer.caseDisplayRepresentations[prayer] else { return [] }
        func text(_ name: LocalizedStringResource, _ language: String) -> String {
            var name = name
            name.locale = Locale(identifier: language)
            return String(localized: name)
        }
        let title = String(localized: names.title), siddur = "Siddur".localized()
        var all: [String] = []
        for name in [title, text(names.title, "he"), text(names.title, "en")] + names.synonyms.map({ text($0, "en") }) + [prayer.siddurName]
        where !all.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            all.append(name)
        }
        return all.map { name in
            let attributes = CSSearchableItemAttributeSet(contentType: .text)
            attributes.title = name
            attributes.displayName = name
            attributes.contentDescription = name == title ? siddur : title + " · " + siddur
            let item = CSSearchableItem(uniqueIdentifier: prayer.rawValue + "/" + name, domainIdentifier: domain, attributeSet: attributes)
            item.expirationDate = .distantFuture // else it's gone after a month
            return item
        }
    }

    /// The page of a result that was tapped.
    static func page(of activity: NSUserActivity) -> AppPage? {
        guard let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let prayer = identifier.split(separator: "/").first.flatMap({ SiriPrayer(rawValue: String($0)) }) else { return nil }
        return .siddur(prayer: prayer.siddurName)
    }
}
