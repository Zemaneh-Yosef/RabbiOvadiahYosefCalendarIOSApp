import Foundation

/// The hillulot of one day, from the year's file: only that day's entries are made (the file is about 1 MB of JSON, and as a tree of
/// values takes many times that; the Android app's HillulotReader).
public enum HillulotReader {
    public struct Hillula: Decodable, Equatable, Sendable {
        public let name, desc, src: String?
    }

    /// - month: from Nissan, 13 for Adar II. In a year without it, Adar has both Adars' hillulot, those named already left out.
    public static func day(month: Int, day: Int, isLeapYear: Bool, in json: Data) -> [Hillula] {
        let adar = !isLeapYear && month >= 12
        func key(_ month: Int) -> String { String(format: "%02d%02d", month, day) }
        let keys = adar ? [key(12), key(13)] : [key(month)]
        let lists: [[Hillula]] = json.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> [[Hillula]] in
            var s = HorizonReader.Scanner(b)
            guard let at = try? s.members(Set(keys)) else { return [] }
            return keys.map { k in at[k].flatMap { try? JSONDecoder().decode([Hillula].self, from: Data(b[$0])) } ?? [] }
        }
        var out = lists.first ?? []
        for h in lists.dropFirst().joined() where !out.contains(where: { $0.name == h.name }) { out.append(h) }
        return out
    }
}
