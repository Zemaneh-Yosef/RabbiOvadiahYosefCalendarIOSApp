import Foundation

/// Where the loaded data are kept between launches: one value (JSON) per key, with the keys and contents the website
/// keeps in IndexedDB (refraction-data.js). Every read and write is best-effort: a failing store means downloads.
public protocol RefractionCache: AnyObject, Sendable {
    func read(_ key: String) -> Data?
    /// As `read`, for data that are kept and read bit by bit: they needn't be in memory.
    func readInPlace(_ key: String) -> Data?
    func write(_ key: String, _ value: Data) throws
    func remove(_ key: String)
    func allKeys() -> [String]
}

extension RefractionCache {
    public func readInPlace(_ key: String) -> Data? { read(key) }
}

/// In memory, for tests and previews.
public final class MemoryRefractionCache: RefractionCache, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    public init() {}
    public func read(_ key: String) -> Data? { lock.lock(); defer { lock.unlock() }; return values[key] }
    public func write(_ key: String, _ value: Data) throws { lock.lock(); values[key] = value; lock.unlock() }
    public func remove(_ key: String) { lock.lock(); values[key] = nil; lock.unlock() }
    public func allKeys() -> [String] { lock.lock(); defer { lock.unlock() }; return Array(values.keys) }
}

/// One file per key under a directory the app passes in: the App Group container, so the app, its widget and the
/// watch app read the same data. Writes are atomic (a reader never sees half a file).
public final class FileRefractionCache: RefractionCache, @unchecked Sendable {
    public let directory: URL
    private let lock = NSLock()

    /// `directory` is created if missing (e.g. `containerURL(forSecurityApplicationGroupIdentifier:)/Refraction`).
    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// A key as a file name: everything but letters, digits, '-', '.' and '_' percent-encoded (':' ',' '|' are in keys).
    static func fileName(_ key: String) -> String {
        var out = ""
        for b in key.utf8 {
            switch b {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"):
                out.append(Character(UnicodeScalar(b)))
            default: out += String(format: "%%%02X", b)
            }
        }
        return out + ".json"
    }

    static func key(ofFile name: String) -> String? {
        guard name.hasSuffix(".json") else { return nil }
        return String(name.dropLast(5)).removingPercentEncoding
    }

    private func url(_ key: String) -> URL { directory.appendingPathComponent(Self.fileName(key)) }

    public func read(_ key: String) -> Data? { try? Data(contentsOf: url(key)) }

    /// Mapped: `write` puts another file in its place and never changes this one, which stays readable, also once it is removed, until
    /// nothing uses it.
    public func readInPlace(_ key: String) -> Data? { try? Data(contentsOf: url(key), options: .alwaysMapped) }

    public func write(_ key: String, _ value: Data) throws {
        lock.lock(); defer { lock.unlock() }
        try value.write(to: url(key), options: .atomic)
    }

    public func remove(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: url(key))
    }

    public func allKeys() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).compactMap(Self.key(ofFile:))
    }
}
