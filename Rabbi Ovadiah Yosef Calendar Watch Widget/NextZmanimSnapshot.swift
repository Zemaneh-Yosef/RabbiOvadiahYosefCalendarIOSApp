//
//  NextZmanimSnapshot.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  The next zmanim as the watch app last computed them, for the complication. Compiled into the watch app (which writes it)
//  and the complication extension (which reads it). The watch app keeps its settings in its own storage, so the
//  complication shows the app's own list instead of computing one with other settings.
//

import Foundation

struct NextZmanimSnapshot: Codable {
    struct Zman: Codable, Hashable {
        /// The name as the app shows it (its language and spelling settings).
        let title: String
        /// The time as the app shows it (12/24 hours), but never with seconds: complications have no room for them.
        let time: String
        let at: Date
    }

    let zmanim: [Zman]

    /// Shared by the watch app and the complication (on the watch, not the phone's container).
    static let appGroup = "group.com.elyjacobi.Rabbi-Ovadiah-Yosef-Calendar"

    private static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("next-zmanim.json")
    }

    static func load() -> NextZmanimSnapshot? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(NextZmanimSnapshot.self, from: data)
    }

    /// Saves it; returns whether it changed (so the complication is reloaded only then).
    @discardableResult
    func save() -> Bool {
        guard let url = Self.url, let data = try? JSONEncoder().encode(self) else { return false }
        if let old = try? Data(contentsOf: url), old == data { return false }
        try? data.write(to: url, options: .atomic)
        return true
    }

    /// The zmanim still to come at `date`, soonest first.
    func upcoming(at date: Date) -> [Zman] {
        zmanim.filter { $0.at > date }.sorted { $0.at < $1.at }
    }
}
