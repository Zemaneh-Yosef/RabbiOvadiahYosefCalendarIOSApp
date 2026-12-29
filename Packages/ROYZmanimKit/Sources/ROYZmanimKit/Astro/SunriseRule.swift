// SunriseRule.swift — the visible sunrise in a forecast's air (the website's sunrise-rule.js): a weighted average of the times that air
// gives as its most sharply bending steps are taken out one by one. The less a time moves when the forecast's corners are rounded, the
// more it counts. See CALCULATION-INVARIANTS.md. Times are epoch milliseconds. The constants are the website's, frozen by its tests.

import Foundation

/// Up to this far (m) above its ground an eye counts as standing on it: the 2 m of a weather sensor and SNAP.
let SUNRISE_GROUND_LIMIT = SENSOR_M + SNAP_M

/// The disagreement (ms) between a version's sharp and rounded times at which it takes half of what is left
private let SCALE_MS = 3000.0
/// The height of the forecast's lowest level (m), and how near a level counts as the eye's own height
private let SENSOR_M = 2.0, SNAP_M = 1.0
/// The Earth's radius (m) over which the average ray is straight
private let EFFECTIVE_RADIUS = 7_400_000.0
/// The points a corner is rounded with, and the least gap (m) between two of them
private let ROUND_STEPS = 8, MIN_GAP_M = 0.01
/// Dry refractivity per hPa times absolute temperature, and 0 C
private let DRY = 77.6e-6, KELVIN = 273.15
/// The share left at which the average stops, and the most that may be left when the levels run out
private let STOP = 1e-4, MAX_RESIDUAL = 1e-3
/// How much an eye at each height (m) goes by the levels up to its own height kept
private let HEIGHTS: [Double] = [2, 30, 60, 100, 150, 200, 300, 450, 650, 900, 1300, 2000]
private let SHARES: [Double] = [0, 0.20589, 0.20598, 0.20602, 0.52635, 0.72475, 0.74359, 0.99965, 0.99966, 0.99966, 1, 1]

enum SunriseRule {
    /// What the rule asks for: the earliest time in the whole place, in the forecast's own air, a version of it, or the average air.
    enum Request { case forecast, version(AtmosphereSpec), average }

    /// `ms`: NaN where the Sun isn't seen; `held`: because the air held a ray from the horizon. `eye`, `angle`: the height above its
    /// ground (m) of the spot it is first seen from, and the horizon's apparent altitude there at the Sun (deg).
    struct Reading {
        var ms = Double.nan
        var held = false
        var eye = 0.0
        var angle = Double.nan
    }

    /// The height (m) of the lowest point of an eye's ray: its own, unless it looks down.
    static func low(_ eye: Double, _ angle: Double) -> Double {
        if angle >= 0 { return eye }
        let a = angle * Double.pi / 180
        return max(SENSOR_M, eye - EFFECTIVE_RADIUS * (a * a) / 2)
    }

    static func weight(_ m: Double) -> Double {
        if m <= HEIGHTS[0] { return 0 }
        guard let i = HEIGHTS.firstIndex(where: { $0 >= m }) else { return 1 }
        return SHARES[i - 1] + (SHARES[i] - SHARES[i - 1]) * (m - HEIGHTS[i - 1]) / (HEIGHTS[i] - HEIGHTS[i - 1])
    }

    private static func between(_ a: ProfileLevel, _ b: ProfileLevel, _ h: Double) -> ProfileLevel {
        let f = (h - a.h) / (b.h - a.h)
        func mix(_ x: Double?, _ y: Double?) -> Double? { if let x, let y { return x + f * (y - x) }; return nil }
        return ProfileLevel(h: h, t: a.t + f * (b.t - a.t), p: a.p * pow(b.p / a.p, f), td: mix(a.td, b.td), rh: mix(a.rh, b.rh))
    }

    /// A column's levels with one at the height m above its ground (one there already serves), and that one's place: the levels up to it
    /// are kept.
    private static func anchor(_ levels: [ProfileLevel], _ m: Double) -> (levels: [ProfileLevel], index: Int) {
        if m <= SUNRISE_GROUND_LIMIT { return (levels, 0) }
        let h = levels[0].h - SENSOR_M + m
        guard let index = levels.firstIndex(where: { $0.h > h - SNAP_M }) else { return (levels, levels.count - 1) }
        if levels[index].h <= h + SNAP_M { return (levels, index) }
        var made = levels
        made.insert(between(levels[index - 1], levels[index], h), at: index)
        return (made, index)
    }

    /// The corners in temperature rounded, each over half the nearer gap on both sides.
    private static func round(_ levels: [ProfileLevel]) -> [ProfileLevel] {
        var out = [levels[0]]
        for i in stride(from: 1, to: levels.count - 1, by: 1) {
            let a = levels[i - 1], b = levels[i], c = levels[i + 1]
            let w = min(b.h - a.h, c.h - b.h) / 2
            let left = (b.t - a.t) / (b.h - a.h), right = (c.t - b.t) / (c.h - b.h)
            for j in 0...ROUND_STEPS {
                let u = 2 * w * Double(j) / Double(ROUND_STEPS), h = b.h - w + u
                if h - out[out.count - 1].h < MIN_GAP_M { continue }
                var node = h < b.h ? between(a, b, h) : between(b, c, h)
                node.t = b.t - left * w + left * u + (right - left) * u * u / (4 * w)
                out.append(node)
            }
        }
        return out + [levels[levels.count - 1]]
    }

    private static func refractivity(_ l: ProfileLevel) -> Double { DRY * l.p / (l.t + KELVIN) }

    /// The levels without the upper end of the step that bends light most, of those above `index`.
    private static func drop(_ levels: [ProfileLevel], _ index: Int) -> [ProfileLevel] {
        var top = index + 1, largest = -Double.infinity
        for i in stride(from: top, to: levels.count, by: 1) {
            let a = levels[i - 1], b = levels[i]
            let bend = (refractivity(a) - refractivity(b)) / (b.h - a.h)
            if bend > largest { largest = bend; top = i }
        }
        var left = levels
        left.remove(at: top)
        return left
    }

    /// A height as the website writes it in the versions' keys.
    private static func text(_ v: Double) -> String { v == v.rounded() && abs(v) < 1e15 ? String(Int(v)) : "\(v)" }

    /// The sunrise in `air` (a path). `high`: some eye is more than SUNRISE_GROUND_LIMIT above its ground. `read` gives the earliest
    /// time in the whole place for a request; each of its answers is asked for once.
    static func time(_ air: AtmosphereSpec, high: Bool, _ read: (Request) throws -> Reading) rethrows -> Double {
        let path = air.path ?? []
        let first = try read(.forecast)
        if !first.ms.isFinite && !first.held { return .nan }
        var average: Reading? = nil
        var m = 0.0
        if high {
            let a = try read(.average)
            average = a
            let winner = a.ms.isFinite && a.angle.isFinite ? a : first
            m = low(winner.eye, winner.angle.isNaN ? 0 : winner.angle)
        }
        func chain(_ floor: Double) throws -> Double {
            var columns = path.map { $0.water == true ? nil : anchor($0.levels, floor) }
            // offsets, so that tiny weights do not amplify the rounding of epoch times
            var left = 1.0, sum = 0.0, origin = Double.nan, step = 0
            while true {
                let last = columns.allSatisfy { c in c.map { $0.levels.count <= $0.index + 2 } ?? true }
                func version(_ rounded: Bool) -> Request {
                    var spec = air
                    spec.key = air.key.map { "\($0)|w3|\(text(floor))|\(step)|\(rounded)" }
                    spec.path = zip(path, columns).map { column, c in
                        guard let c else { return column }
                        var column = column
                        column.levels = rounded ? round(c.levels) : c.levels
                        return column
                    }
                    return .version(spec)
                }
                let sharp = step == 0 && floor == 0 ? first : try read(version(false))
                if sharp.ms.isFinite {
                    if !origin.isFinite { origin = sharp.ms }
                    let rounded = last ? sharp : try read(version(true))
                    let off = sharp.ms - rounded.ms
                    let w = rounded.ms.isFinite ? SCALE_MS * SCALE_MS / (SCALE_MS * SCALE_MS + off * off) : 0
                    sum += left * w * (sharp.ms - origin)
                    left *= 1 - w
                    // the last time read takes the rest
                    if left < STOP { return origin + sum + left * (sharp.ms - origin) }
                }
                if last { break }
                for i in columns.indices { if let c = columns[i], c.levels.count > c.index + 2 { columns[i]!.levels = drop(c.levels, c.index) } }
                step += 1
            }
            if left <= MAX_RESIDUAL { return origin + sum / (1 - left) }
            if average == nil { average = try read(.average) }
            return average!.ms
        }
        let ground = try chain(0)
        if m <= SUNRISE_GROUND_LIMIT { return ground }
        let raised = try chain(m), w = weight(m)
        return w == 1 ? raised : ground + w * (raised - ground)
    }
}
