// SkyColors.swift — the sky's colours by the Sun's depression and the refraction the Sun is drawn with (the website's
// /horizon-3d view, assets/js/horizon-3d/index.js skyAt / refractionTrue / refractionApparent; the Android app's SkyColors).

import Foundation

/// An opaque sRGB colour, 0...255 per channel.
public struct SkyRGB: Hashable, Sendable {
    public var r: Int, g: Int, b: Int
    public init(_ r: Int, _ g: Int, _ b: Int) { self.r = r; self.g = g; self.b = b }
    init(hex: UInt32) { self.init(Int(hex >> 16 & 0xff), Int(hex >> 8 & 0xff), Int(hex & 0xff)) }
    /// "#rrggbb", as the website writes it.
    public var hex: String { String(format: "#%02x%02x%02x", r, g, b) }
    /// Components 0...1.
    public var unit: (r: Double, g: Double, b: Double) { (Double(r) / 255, Double(g) / 255, Double(b) / 255) }
}

/// The sky at a depression of the Sun: high up, at the horizon, and how much to darken the ground (0 = day, 0.84 = night).
public struct Sky: Hashable, Sendable {
    public var zenith: SkyRGB
    public var horizon: SkyRGB
    public var dark: Double
}

public enum SkyColors {
    /// The Sun's angular radius (deg), for drawing it.
    public static let sunRadiusDeg = 0.2666

    /// [depression (deg; negative: the Sun up), sky, horizon, darkening of the ground]
    static let stops: [(Double, UInt32, UInt32, Double)] = [
        (-6, 0x6fa3dc, 0xe3edf7, 0),
        (0, 0x5b88c2, 0xf3c993, 0.05),
        (3, 0x3f5f92, 0xe7955f, 0.2),
        (6, 0x263a63, 0xa8677a, 0.4),
        (9, 0x16223f, 0x4c4466, 0.58),
        (12, 0x0c1427, 0x25283f, 0.7),
        (15, 0x070b18, 0x11141f, 0.78),
        (18, 0x04060c, 0x06080f, 0.84),
    ]

    /// The sky with the Sun's centre `depressionDeg` below the horizon (negative: above it).
    public static func at(depressionDeg: Double) -> Sky {
        let d = max(stops[0].0, min(18, depressionDeg))
        var i = 0
        while i < stops.count - 2 && d > stops[i + 1].0 { i += 1 }
        let a = stops[i], b = stops[i + 1]
        let f = (d - a.0) / (b.0 - a.0)
        return Sky(zenith: mix(a.1, b.1, f), horizon: mix(a.2, b.2, f), dark: a.3 + (b.3 - a.3) * f)
    }

    static func mix(_ a: UInt32, _ b: UInt32, _ f: Double) -> SkyRGB {
        let x = SkyRGB(hex: a), y = SkyRGB(hex: b)
        func ch(_ p: Int, _ q: Int) -> Int { Int((Double(p) + Double(q - p) * f).rounded()) }
        return SkyRGB(ch(x.r, y.r), ch(x.g, y.g), ch(x.b, y.b))
    }

    /// a + (b - a) * f per channel of two opaque 0xAARRGGBB colours, opaque (the Android app's SkyColors.mix: worked in
    /// single precision, halves rounded up).
    static func mix(argb a: UInt32, _ b: UInt32, _ f: Float) -> UInt32 {
        func ch(_ shift: UInt32) -> UInt32 {
            let x = Float(a >> shift & 0xff), y = Float(b >> shift & 0xff)
            return UInt32((x + (y - x) * f + 0.5).rounded(.down)) << shift
        }
        return 0xff00_0000 | ch(16) | ch(8) | ch(0)
    }

    /// Refraction (deg) of a body at true altitude `h` (deg), standard air: Sæmundsson (1986). Meant for h above about -1.
    public static func refractionTrue(_ h: Double) -> Double { 1.02 / tan((h + 10.3 / (h + 5.11)) * DEG) / 60 }

    /// Refraction (deg) at apparent altitude `h` (deg), standard air: Bennett (1982).
    public static func refractionApparent(_ h: Double) -> Double { 1 / tan((h + 7.31 / (h + 4.4)) * DEG) / 60 }

    /// Where a true altitude is seen in standard air; at or below -1.5 deg it is left as is (out of sight anyway).
    public static func apparentAltitude(_ trueDeg: Double) -> Double {
        trueDeg > -1.5 ? trueDeg + refractionTrue(max(trueDeg, -1)) : trueDeg
    }
}
