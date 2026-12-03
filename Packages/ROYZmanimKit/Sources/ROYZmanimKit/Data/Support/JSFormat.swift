import Foundation

/// Helpers that reproduce JavaScript's number and date formatting exactly, so the requests (URLs) and cache keys
/// this port builds are byte-for-byte the website's.
enum JSFormat {
    /// `x.toFixed(digits)`: the exact decimal value of the double, rounded half away from zero (JS picks the larger n
    /// on a tie, after taking the sign apart). `String(format:)` rounds ties to even, which differs on exact ties.
    static func toFixed(_ x: Double, _ digits: Int) -> String {
        if !x.isFinite { return x.isNaN ? "NaN" : (x > 0 ? "Infinity" : "-Infinity") }
        if abs(x) >= 1e21 { return string(x) }
        let negative = x < 0
        // the exact binary value in decimal (glibc / Darwin print exact digits for any precision)
        let exact = String(format: "%.120f", abs(x))
        guard let dot = exact.firstIndex(of: ".") else { return exact }
        var intDigits = Array(exact[exact.startIndex..<dot])
        let frac = Array(exact[exact.index(after: dot)...])
        var keep = Array(frac.prefix(digits))
        let rest = frac.dropFirst(digits)
        let roundUp = (rest.first.map { $0 >= "5" }) ?? false
        if roundUp {
            // add one unit in the last kept place
            var all = intDigits + keep
            var i = all.count - 1
            var carry = true
            while carry && i >= 0 {
                if all[i] == "9" { all[i] = "0"; i -= 1 } else {
                    all[i] = Character(UnicodeScalar(all[i].asciiValue! + 1)); carry = false
                }
            }
            if carry { all.insert("1", at: 0) }
            intDigits = Array(all.prefix(all.count - keep.count))
            keep = Array(all.suffix(keep.count))
        }
        var s = String(intDigits)
        if digits > 0 { s += "." + String(keep) }
        // JS: (-0.00001).toFixed(2) is "-0.00"; the sign is kept whenever x < 0
        return (negative ? "-" : "") + s
    }

    /// `String(x)` for a number: the shortest round-trip digits, integers without ".0".
    static func string(_ x: Double) -> String {
        if x.isNaN { return "NaN" }
        if x.isInfinite { return x > 0 ? "Infinity" : "-Infinity" }
        if x == 0 { return "0" }
        if x == x.rounded(), abs(x) < 1e21 { return String(format: "%.0f", x) }
        var s = "\(x)"   // Swift's description is the shortest round-trip form, as JS's
        // exponent form: Swift "1e-07" -> JS "1e-7"; Swift "1.5e+22" -> JS "1.5e+22"
        if let e = s.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            let mant = s[..<e]
            var exp = String(s[s.index(after: e)...])
            var sign = "+"
            if exp.hasPrefix("-") { sign = "-"; exp.removeFirst() } else if exp.hasPrefix("+") { exp.removeFirst() }
            while exp.count > 1 && exp.hasPrefix("0") { exp.removeFirst() }
            s = "\(mant)e\(sign)\(exp)"
        }
        return s
    }

    /// `Math.round` (half up, toward +Infinity).
    static func round(_ x: Double) -> Double { (x + 0.5).rounded(.down) }

    /// The UTC calendar date of an instant, "YYYY-MM-DD" (`new Date(ms).toISOString().slice(0, 10)`).
    static func utcDate(_ ms: Double) -> String {
        let d = civil(fromDays: Int((ms / 86_400_000).rounded(.down)))
        return isoDate(d.y, d.m, d.d)
    }

    static func isoDate(_ y: Int, _ m: Int, _ d: Int) -> String {
        let ys = y >= 0 && y <= 9999 ? String(format: "%04d", y) : (y < 0 ? String(format: "-%06d", -y) : String(format: "+%06d", y))
        return "\(ys)-\(String(format: "%02d", m))-\(String(format: "%02d", d))"
    }

    /// Days since 1970-01-01 of a proleptic Gregorian date (`Date.UTC(y, m - 1, d) / 86400000`).
    static func days(_ y: Int, _ m: Int, _ d: Int) -> Int {
        // Howard Hinnant's days_from_civil
        let y2 = m <= 2 ? y - 1 : y
        let era = (y2 >= 0 ? y2 : y2 - 399) / 400
        let yoe = y2 - era * 400
        let mp = (m + 9) % 12
        let doy = (153 * mp + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    /// `Date.UTC(y, m - 1, d, h)` in ms, with JS's overflow of the month / day.
    static func utc(_ y: Int, _ m: Int, _ d: Int, _ h: Double = 0) -> Double {
        // normalise the month as Date.UTC does
        let mm = m - 1
        let yy = y + Int((Double(mm) / 12).rounded(.down))
        let mn = ((mm % 12) + 12) % 12 + 1
        return Double(days(yy, mn, 1) + d - 1) * 86_400_000 + h * 3_600_000
    }

    static func civil(fromDays z0: Int) -> (y: Int, m: Int, d: Int) {
        let z = z0 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (m <= 2 ? y + 1 : y, m, d)
    }

    /// Parse an ISO 8601 instant ("2026-11-30T06:00:00Z", "...+02:00", fractional seconds) to epoch ms, as `Date.parse`.
    static func parseInstant(_ s: String) -> Double? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return (d.timeIntervalSince1970 * 1000).rounded() }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d.timeIntervalSince1970 * 1000 }
        return nil
    }
}

