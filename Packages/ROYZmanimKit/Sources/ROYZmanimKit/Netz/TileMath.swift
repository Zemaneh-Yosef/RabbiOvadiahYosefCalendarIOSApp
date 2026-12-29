// TileMath.swift — web-Mercator tile arithmetic and the packed 16-bit tile formats the panorama keeps in memory (the
// Android app's TerrainTiles companion; the website's ground-height.js / horizon-3d/terrain.js for the Mercator maths).

import Foundation

/// A web-Mercator tile: zoom, column, row.
public struct TileKey: Hashable, Sendable, CustomStringConvertible {
    public var z: Int, x: Int, y: Int
    public init(_ z: Int, _ x: Int, _ y: Int) { self.z = z; self.x = x; self.y = y }
    public var description: String { "\(z)/\(x)/\(y)" }

    /// The tile of zoom `z` holding normalized Mercator coordinates (0...1; x wraps, y is clamped).
    static func at(_ z: Int, _ xf: Double, _ yf: Double) -> TileKey {
        let n = 1 << z
        return TileKey(z, ((Int((xf * Double(n)).rounded(.down)) % n) + n) % n, max(0, min(n - 1, Int((yf * Double(n)).rounded(.down)))))
    }
}

public enum TileMath {
    public static let tile = 256
    /// Earth's equator (m) on the web-Mercator sphere.
    static let equatorM = 40075016.686

    /// Normalized web-Mercator coordinates (0...1, x east from the antimeridian, y south from the top) of a point.
    public static func mercator(lat: Double, lon: Double) -> (x: Double, y: Double) {
        let l = max(-85.05, min(85.05, lat)) * DEG
        return ((lon + 180) / 360, (1 - asinh(tan(l)) / .pi) / 2)
    }

    /// The zoom-`z` tile holding a point and the pixel's index in it (row-major, rows north to south), as the website's
    /// ground-height.js reads one height.
    public static func pixel(lat: Double, lon: Double, zoom z: Int) -> (key: TileKey, index: Int) {
        let n = Double(1 << z), t = Double(tile)
        let m = mercator(lat: lat, lon: lon)
        let px = m.x * n * t, py = m.y * n * t
        let tx = Int(flooredMod((px / t).rounded(.down), n))
        let ty = max(0, min(Int(n) - 1, Int((py / t).rounded(.down))))
        let row = max(0, min(tile - 1, Int((py - Double(ty) * t).rounded(.down))))
        let col = max(0, min(tile - 1, Int((px - (px / t).rounded(.down) * t).rounded(.down))))
        return (TileKey(z, tx, ty), row * tile + col)
    }

    static func flooredMod(_ a: Double, _ b: Double) -> Double { a - (a / b).rounded(.down) * b }

    // MARK: Packed tiles

    /// A height (m) in 16 bits: quarter metres above -500 m, unsigned (-500 m to 15,883 m).
    public static func packHeight(_ m: Double) -> UInt16 { UInt16(max(0, min(65535, ((m + 500) * 4).rounded()))) }
    @inline(__always) public static func unpackHeight(_ v: UInt16) -> Float { Float(v) * 0.25 - 500 }

    /// A packed pixel that holds no height (it unpacks to -500 m, lower than any ground).
    static let noHeight: UInt16 = 0
    /// The Terrarium height of an empty pixel (R, G and B all 0), m.
    static let terrariumOffsetM = -32768.0

    /// The height (m) of the i-th pixel of a Terrarium tile (h = R*256 + G + B/256 - 32768), or nil where it can't be one: not
    /// opaque, empty, or outside the guard's limits for ground. `aws`: its sea bed (bathymetry), however deep, is sea level, as the
    /// server's tiles have it. The website's ground-height.js.
    static func terrariumHeight(_ img: PNG.Image, _ i: Int, aws: Bool) -> Double? {
        let (r, g, b) = img.rgb(i)
        let h = Double(r) * 256 + Double(g) + Double(b) / 256 + terrariumOffsetM
        let (low, high) = AtmosphereGuard.Limits.groundM
        guard img.isOpaque(i), h != terrariumOffsetM, h <= high, aws || h >= low else { return nil }
        return aws ? max(0, h) : h
    }

    /// The heights of a decoded Terrarium tile, packed (`terrariumHeight`; `noHeight` where there is none). nil unless 256 x 256.
    static func terrarium(_ img: PNG.Image, clampSea: Bool) -> [UInt16]? {
        guard img.width == tile, img.height == tile else { return nil }
        var out = [UInt16](repeating: 0, count: tile * tile)
        for i in 0..<out.count {
            out[i] = terrariumHeight(img, i, aws: clampSea).map(packHeight) ?? noHeight
        }
        return out
    }

    /// Opaque 0xAARRGGBB pixels packed as RGB565; 0 is kept free to mean "no imagery" (a black pixel becomes 1).
    public static func packColours(_ argb: [UInt32]) -> [UInt16] {
        argb.map { c in
            let v = UInt16(truncatingIfNeeded: ((c >> 8) & 0xF800) | ((c >> 5) & 0x07E0) | ((c >> 3) & 0x001F))
            return v == 0 ? 1 : v
        }
    }

    /// Opaque 0xAARRGGBB of a packed RGB565 pixel, or 0 where there is none.
    @inline(__always) public static func unpackColour(_ v: UInt16) -> UInt32 {
        if v == 0 { return 0 }
        let r = UInt32(v >> 11) & 0x1F, g = UInt32(v >> 5) & 0x3F, b = UInt32(v) & 0x1F
        return 0xFF00_0000 | ((r << 3 | r >> 2) << 16) | ((g << 2 | g >> 4) << 8) | (b << 3 | b >> 2)
    }
}
