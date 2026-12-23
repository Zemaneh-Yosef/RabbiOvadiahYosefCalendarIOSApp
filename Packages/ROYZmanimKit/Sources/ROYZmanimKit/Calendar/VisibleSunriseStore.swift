// VisibleSunriseStore.swift — the visible sunrises computed, kept in a file so the next launch (or a widget) shows them at once
// instead of the sea-level sunrise while they are ray traced again (the Android app's RefractionSupport.VisibleSunriseStore).

import Foundation

/// A file of computed visible sunrises, by place, settings and date, each with the fingerprint of the data it was computed
/// from: an entry is used only while the data are the same. Only yesterday and later are kept. Thread-safe.
public final class VisibleSunriseStore: @unchecked Sendable {
    /// The store the calendars use; nil = none (memory only). Set once at launch.
    public static var shared: VisibleSunriseStore?

    static let fileName = "visible-sunrises.json"
    static let maxEntries = 400

    private struct Entry: Codable { var f: String; var ms: Double? }

    private let url: URL
    /// Now, epoch milliseconds (which entries are past); tests pass their frozen clock.
    private let now: @Sendable () -> Double
    private let lock = NSLock()
    private var entries: [String: Entry]?
    /// Keys in the order they were added (the oldest are dropped past maxEntries).
    private var order: [String] = []
    private var writeQueued = false
    private let writer = DispatchQueue(label: "visible-sunrise-store", qos: .utility)

    public init(directory: URL, now: @escaping @Sendable () -> Double = DataEnvironment.systemClock) {
        url = directory.appendingPathComponent(Self.fileName)
        self.now = now
    }

    /// The stored time (epoch ms; NaN = the Sun isn't seen to rise) when it was computed from data with this fingerprint.
    public func get(_ key: String, fingerprint: String) -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard let e = load()[key], e.f == fingerprint else { return nil }
        return e.ms ?? .nan
    }

    /// The stored time whatever data it was computed from: a close estimate while it is computed again from newer data. nil: none, or
    /// the Sun wasn't seen to rise.
    func getOlder(_ key: String) -> Double? {
        lock.lock(); defer { lock.unlock() }
        return load()[key]?.ms
    }

    public func put(_ key: String, fingerprint: String, ms: Double) {
        lock.lock()
        var map = load()
        if map[key] == nil { order.append(key) }
        map[key] = Entry(f: fingerprint, ms: ms.isFinite ? ms : nil)
        entries = map
        let queue = !writeQueued
        writeQueued = true
        lock.unlock()
        if queue { writer.asyncAfter(deadline: .now() + 0.5) { self.save() } } // one write for several days computed in a row
    }

    /// Must be called with the lock held.
    private func load() -> [String: Entry] {
        if let e = entries { return e }
        var map: [String: Entry] = [:]
        if let data = try? Data(contentsOf: url), let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            map = decoded
        }
        order = map.keys.sorted { (Self.date(of: $0) ?? "") < (Self.date(of: $1) ?? "") }
        entries = map
        return map
    }

    private func save() {
        lock.lock()
        writeQueued = false
        var map = load()
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let y = utc.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: now() / 1000 - 86400)) // a place may be a day behind
        let yesterday = PlainDate(year: y.year!, month: y.month!, day: y.day!).description
        for k in map.keys where (Self.date(of: k) ?? "") < yesterday { map[k] = nil }
        order.removeAll { map[$0] == nil }
        while order.count > Self.maxEntries { map[order.removeFirst()] = nil }
        entries = map
        let data = try? JSONEncoder().encode(map)
        lock.unlock()
        guard let data else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// The date a key ends with (yyyy-MM-dd).
    static func date(of key: String) -> String? {
        key.split(separator: "|").last.map(String.init)
    }
}
