// NumberAndDateHelpers.swift — small number and date helpers used across the package.

import Foundation

/// Degrees to radians.
let DEG = Double.pi / 180

extension Double {
    /// An angle in degrees wrapped into [0, 360).
    var wrappedDegrees: Double {
        (truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }

    /// The number as written in URLs and keys: whole numbers without ".0", others in the shortest form that reads back
    /// the same.
    var compactString: String {
        if self == rounded(), abs(self) < 1e15 { return String(Int64(self)) }
        return "\(self)"
    }
}

/// Dates in UTC (the weather services' days and times).
enum UTCCalendar {
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// The UTC date of an instant, "yyyy-MM-dd".
    static func dateString(epochMs: Double) -> String {
        let d = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: epochMs / 1000))
        return String(format: "%04d-%02d-%02d", d.year!, d.month!, d.day!)
    }

    /// The instant (epoch ms) of a UTC date and hour.
    static func epochMs(_ year: Int, _ month: Int, _ day: Int, _ hour: Double = 0) -> Double {
        let date = calendar.date(from: DateComponents(year: year, month: month, day: day))!
        return date.timeIntervalSince1970 * 1000 + hour * 3_600_000
    }

    /// An ISO 8601 instant ("2026-11-30T06:00:00Z", "...+02:00", with or without fractional seconds) in epoch ms.
    static func parseInstant(_ s: String) -> Double? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return (d.timeIntervalSince1970 * 1000).rounded() }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d.timeIntervalSince1970 * 1000 }
        return nil
    }
}
