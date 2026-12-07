// SkyColors.swift — colour mixing and the refraction the Sun is drawn with (the website's /horizon-3d view,
// assets/js/horizon-3d/index.js refractionTrue / refractionApparent; the Android app's SkyColors). The sky itself is
// PhysicalSky.

import Foundation

public enum SkyColors {
    /// The Sun's angular radius (deg), for drawing it.
    public static let sunRadiusDeg = 0.2666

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
