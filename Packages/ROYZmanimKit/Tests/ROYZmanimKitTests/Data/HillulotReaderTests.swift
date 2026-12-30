import XCTest
@testable import ROYZmanimKit

final class HillulotReaderTests: XCTestCase {
    /// The app's own files.
    private func file(_ language: String) throws -> Data {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { root.deleteLastPathComponent() }
        return try Data(contentsOf: root.appendingPathComponent("Rabbi Ovadiah Yosef Calendar/hiloulah_\(language).json"))
    }

    /// Every day, against the whole file as a tree.
    func testEveryDayIsAsInTheWholeFile() throws {
        for language in ["en", "he"] {
            let data = try file(language), whole = try JSONDecoder().decode([String: [HillulotReader.Hillula]].self, from: data)
            func list(_ m: Int, _ d: Int) -> [HillulotReader.Hillula] { whole[String(format: "%02d%02d", m, d)] ?? [] }
            var found = 0
            for m in 1...13 {
                for d in 1...30 {
                    let leap = HillulotReader.day(month: m, day: d, isLeapYear: true, in: data)
                    XCTAssertEqual(leap, list(m, d), "\(language) \(m) \(d)")
                    found += leap.count
                }
            }
            XCTAssertEqual(found, whole.values.reduce(0) { $0 + $1.count })
            for d in 1...30 {
                var both = list(12, d)
                for h in list(13, d) where !both.contains(where: { $0.name == h.name }) { both.append(h) }
                for m in [12, 13] { XCTAssertEqual(HillulotReader.day(month: m, day: d, isLeapYear: false, in: data), both, "\(language) Adar \(d)") }
            }
        }
    }

    func testWhatIsNotTheFileGivesNone() {
        for t in ["", "[]", "{", #"{"0101":3}"#] { XCTAssertEqual(HillulotReader.day(month: 1, day: 1, isLeapYear: false, in: Data(t.utf8)), [], t) }
    }
}
