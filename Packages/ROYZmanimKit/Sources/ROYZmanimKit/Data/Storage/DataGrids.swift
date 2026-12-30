import Foundation

/// Where each kind of data changes from one place to the next: the grids of the sources themselves, as measured (30 December 2026; the
/// measurements are in CALCULATION-INVARIANTS.md). A place is in one cell of each, and its data are used until another cell is entered
/// (Android's DataGrids).
enum DataGrids {
    /// A cell of a grid, by its row and column.
    struct Cell: Equatable { let row, col: Int }

    private static func turn(_ col: Double, _ columns: Int) -> Int {
        let c = Int(col) % columns
        return c < 0 ? c + columns : c
    }

    // ── haze: CAMS global, every 0.4 degrees from the south pole and from 180 W ──
    private static let hazeDeg = 0.4

    /// The CAMS cell of a place. (Open-Meteo reports places to 0.1 degrees, but the values change only from one of these to the next.)
    static func haze(_ lat: Double, _ lon: Double) -> Cell {
        Cell(row: Int(((lat + 90) / hazeDeg + 0.5).rounded(.down)),
             col: turn(((lon + 180) / hazeDeg + 0.5).rounded(.down), Int((360 / hazeDeg).rounded())))
    }

    // ── the monthly averages: ECMWF's O1280 grid (about 9 km), whose rows hold fewer cells towards the poles ──
    private static let rowsToEquator = 1280
    private static let rowDeg = 180 / (2 * Double(rowsToEquator) + 0.5)
    /// Open-Meteo reports a cell's centre as a float: this close to a centre of the grid it is one.
    private static let centreDeg = 1e-3

    private static func cellsInRow(_ row: Int) -> Int { 20 + 4 * min(row, 2 * rowsToEquator - 1 - row) }

    /// The cell of a place, rows from the north.
    static func averages(_ lat: Double, _ lon: Double) -> Cell {
        let row = min(2 * rowsToEquator - 1, max(0, rowsToEquator - 1 - Int((lat / rowDeg).rounded(.down))))
        let n = cellsInRow(row)
        return Cell(row: row, col: turn((lon / (360 / Double(n)) + 0.5).rounded(.down), n))
    }

    /// Whether a centre Open-Meteo reported is one of the grid's: when it isn't, the averages came from another grid, whose cells aren't
    /// known.
    static func isAveragesCentre(_ lat: Double, _ lon: Double) -> Bool {
        guard abs(lat) <= 90, abs(lon) <= 360 else { return false }
        let row = averages(lat, lon).row
        let step = 360 / Double(cellsInRow(row))
        let dLat = (Double(rowsToEquator - 1 - row) + 0.5) * rowDeg - lat
        let dLon = lon - (lon / step).rounded(.toNearestOrEven) * step
        return abs(dLat) < centreDeg && abs(dLon) < centreDeg
    }

    // ── light pollution: the World Atlas (30 arc-seconds) as the refraction server reads it (zemaneh-shamayim light_pollution.py: TOP, LEFT, PX) ──
    private static let skyTop = 85.0541668645001
    private static let skyLeft = -180.00000000000003
    private static let skyPx = 0.008333330000000002

    static func sky(_ lat: Double, _ lon: Double) -> Cell {
        Cell(row: Int(((skyTop - lat) / skyPx).rounded(.down)), col: Int(((lon - skyLeft) / skyPx).rounded(.down)))
    }

    // ── the forecast: no edges ──
    /// How far from its own place a forecast is used, metres. Its air is blended along the path, so the times drift with the distance and
    /// don't jump where one of the model's cells ends. Over this distance they moved by 0.1 to 0.2 s in the middle, and within 1.5 s 95
    /// times in 100 (44 places; over 1 km: 0.6 s and 4.4 s).
    static let forecastM = 250.0
}

/// Whether the phone has moved, or its position only wanders (Android's LocationResolver.isSamePlace).
public enum PositionNoise {
    /// A position's accuracy is the radius the phone is in 68 times in 100; this many times it is the one it is in 95 times in 100, for
    /// errors spread normally in both directions.
    private static let radius95 = (log(1 - 0.95) / log(1 - 0.68)).squareRoot()

    /// Whether a new position can be of the same place as the last one: whether they are no further apart than their own errors explain.
    /// The last one's counts for no more than the new one's, so that a rough first position gives way to a precise one.
    /// - accuracy: the new one's, in metres. lastAccuracy: the last one's; nil: not known.
    public static func isSamePlace(metres: Double, accuracy: Double, lastAccuracy: Double?) -> Bool {
        let a = max(0, accuracy)
        return metres <= radius95 * hypot(a, min(a, max(0, lastAccuracy ?? a)))
    }
}
