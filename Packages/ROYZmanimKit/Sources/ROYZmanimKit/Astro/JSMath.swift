// JSMath.swift — JavaScript's number semantics where the port needs them to match the website bit for bit.

import Foundation

enum JS {
    /// JavaScript's `a % b` (truncated remainder, sign of the dividend).
    @inline(__always) static func mod(_ a: Double, _ b: Double) -> Double { a.truncatingRemainder(dividingBy: b) }

    /// JavaScript's `Math.round` (halves round up, toward +infinity).
    @inline(__always) static func round(_ x: Double) -> Double {
        let f = Foundation.floor(x)
        return x - f >= 0.5 ? f + 1 : f
    }

    /// JavaScript's `Math.hypot` for two values.
    @inline(__always) static func hypot(_ a: Double, _ b: Double) -> Double { Foundation.hypot(a, b) }

    /// JavaScript's `Math.hypot` for three values.
    @inline(__always) static func hypot(_ a: Double, _ b: Double, _ c: Double) -> Double {
        let m = max(abs(a), abs(b), abs(c))
        if m == 0 || !m.isFinite { return m }
        let x = a / m, y = b / m, z = c / m
        return (x * x + y * y + z * z).squareRoot() * m
    }

    /// Wraps an angle into [0, 360) as the JS `((x % 360) + 360) % 360`.
    @inline(__always) static func wrap360(_ x: Double) -> Double { mod(mod(x, 360) + 360, 360) }

    /// JavaScript's `Number.isFinite` on an optional.
    @inline(__always) static func finite(_ x: Double?) -> Bool { x.map { $0.isFinite } ?? false }
}

let DEG = Double.pi / 180
