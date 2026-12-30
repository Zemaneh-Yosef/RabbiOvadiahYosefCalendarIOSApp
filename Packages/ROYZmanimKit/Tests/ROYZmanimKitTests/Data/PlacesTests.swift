import XCTest
@testable import ROYZmanimKit

/// Which stored place serves a location: each kind of data until its own source's cell ends (Android's RefractionRepositoryPlacesTest).
final class PlacesTests: XCTestCase {
    private func cell(_ lat: Double, _ lon: Double, _ kind: String, _ v: JSONValue) -> JSONValue {
        .object(["lat": .number(lat), "lon": .number(lon), kind: v])
    }
    private func centre(_ lat: Double, _ lon: Double) -> JSONValue { .array([.number(lat), .number(lon)]) }

    /// CAMS's values change at 31.8 and 32.2 N, and at 35.0 and 35.4 E (measured), whatever centre Open-Meteo reports.
    func testHazeServesItsWholeCellAndNoneOfTheNext() {
        let c = cell(31.81, 35.01, "haze", centre(31.8, 35.0))
        XCTAssertTrue(RefractionStore.serves(.haze, c, 32.19, 35.39))
        XCTAssertFalse(RefractionStore.serves(.haze, c, 31.79, 35.01))
        XCTAssertFalse(RefractionStore.serves(.haze, c, 32.21, 35.01))
        XCTAssertFalse(RefractionStore.serves(.haze, c, 31.81, 34.99))
        XCTAssertFalse(RefractionStore.serves(.haze, c, 31.81, 35.41))
        XCTAssertEqual(DataGrids.haze(0, 180), DataGrids.haze(0, -180))
    }

    func testAveragesServeTheirCellOfTheGrid() {
        let row = 180 / 2560.5, lat = 452.5 * row // a row's middle, about 31.81
        let index = 1279 - 452, step = 360 / Double(20 + 4 * index), lon = 338 * step
        XCTAssertEqual(DataGrids.averages(lat, lon), DataGrids.Cell(row: index, col: 338))
        XCTAssertTrue(DataGrids.isAveragesCentre(lat, lon))
        let c = cell(lat + 0.49 * row, lon - 0.49 * step, "normals", centre(lat, lon))
        XCTAssertTrue(RefractionStore.serves(.normals, c, lat - 0.49 * row, lon + 0.49 * step))
        XCTAssertFalse(RefractionStore.serves(.normals, c, lat + 0.51 * row, lon))
        XCTAssertFalse(RefractionStore.serves(.normals, c, lat, lon + 0.51 * step))
        // from another grid: only the place itself
        let other = cell(lat, lon, "normals", centre(lat + 0.02, lon))
        XCTAssertTrue(RefractionStore.serves(.normals, other, lat, lon))
        XCTAssertFalse(RefractionStore.serves(.normals, other, lat, lon + 0.001))
    }

    func testAForecastServesNearItsPlaceOnly() {
        let c = cell(31.7780, 35.2354, "forecast", centre(31.7650, 35.2500))
        XCTAssertTrue(RefractionStore.serves(.forecast, c, 31.7800, 35.2354)) // 222 m
        XCTAssertFalse(RefractionStore.serves(.forecast, c, 31.7805, 35.2354)) // 278 m
        XCTAssertFalse(RefractionStore.serves(.forecast, c, 31.7650, 35.2500)) // the cell's centre
    }

    func testDataWithoutACellServeTheirOwnPlaceOnly() {
        for kind in [RefractionStore.Kind.forecast, .normals, .haze] {
            let c = cell(31.7780, 35.2354, kind.rawValue, .null)
            XCTAssertTrue(RefractionStore.serves(kind, c, 31.7780, 35.2354), kind.rawValue)
            XCTAssertFalse(RefractionStore.serves(kind, c, 31.77815, 35.2354), kind.rawValue) // 17 m
        }
    }

    // ── GPS noise is told from a move by what each fix says of its own accuracy (Android's SamePlaceTest) ──

    func testNoiseIsNotAMove() {
        XCTAssertTrue(PositionNoise.isSamePlace(metres: 0, accuracy: 0, lastAccuracy: 0))
        XCTAssertTrue(PositionNoise.isSamePlace(metres: 40, accuracy: 20, lastAccuracy: 20))
        XCTAssertFalse(PositionNoise.isSamePlace(metres: 50, accuracy: 20, lastAccuracy: 20))
        XCTAssertFalse(PositionNoise.isSamePlace(metres: 20, accuracy: 5, lastAccuracy: 5))
    }

    func testARoughFixDoesNotReplaceAPreciseOneItAgreesWith() {
        XCTAssertTrue(PositionNoise.isSamePlace(metres: 1000, accuracy: 2000, lastAccuracy: 5))
        XCTAssertFalse(PositionNoise.isSamePlace(metres: 5000, accuracy: 2000, lastAccuracy: 5))
    }

    func testAPreciseFixReplacesARoughOne() {
        XCTAssertFalse(PositionNoise.isSamePlace(metres: 300, accuracy: 5, lastAccuracy: 2000))
        XCTAssertFalse(PositionNoise.isSamePlace(metres: 300, accuracy: 5, lastAccuracy: nil))
    }
}
