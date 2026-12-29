import Foundation

/// The ground height at a point, from the refraction server's terrain tiles (/v1/terrain-tiles: the heights its
/// horizons are computed from), else the AWS Terrain Tiles (the same Terrarium format, worldwide) (ground-height.js).
/// One 256 x 256 PNG at zoom 14. The server makes a tile the first time it is asked for; after 2.5 s the AWS tile is
/// used instead, and so it is where the server's is damaged or holds no height there.
public enum GroundHeight {
    static let awsTerrarium = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium"
    static let zoom = 14
    static let serverWaitS = 2.5
    /// Time for a large tile (107 KiB) on slow 3G with a new connection (the website's load-invariants.md).
    static let awsWaitS = 4.0

    /// Metres above sea level (the sea, and AWS's sea bed, at 0).
    public static func fetch(_ env: DataEnvironment, lat: Double, lon: Double) async throws -> Double {
        let n = pow(2.0, Double(zoom))
        let l = max(-85.05, min(85.05, lat)) * .pi / 180
        let px = (lon + 180) / 360 * n * 256, py = (1 - asinh(tan(l)) / .pi) / 2 * n * 256
        let x = Int(((px / 256).rounded(.down)).truncatingRemainder(dividingBy: n)), y = Int((py / 256).rounded(.down))
        let i = min(255, Int((py - Double(y) * 256).rounded(.down))) * 256 + min(255, Int((px - (px / 256).rounded(.down) * 256).rounded(.down)))
        func sample(_ url: String, _ timeout: TimeInterval, aws: Bool) async throws -> Double {
            let r = try await env.get(url, timeout: timeout)
            if !r.ok { throw DataError.message("terrain tile: HTTP \(r.status)") }
            let img = try PNG.decode(r.body)
            guard img.width == 256, img.height == 256 else { throw DataError.message("terrain tile: \(img.width) x \(img.height)") }
            guard let h = TileMath.terrariumHeight(img, i, aws: aws) else { throw DataError.message("terrain tile: invalid ground pixel") }
            return h
        }
        let tile = "\(zoom)/\(x)/\(y).png"
        do { return try await sample("\(env.serverURL)/v1/terrain-tiles/\(tile)", serverWaitS, aws: false) }
        catch { return try await sample("\(awsTerrarium)/\(tile)", awsWaitS, aws: true) }
    }
}

/// A minimal PNG reader (8-bit greyscale / RGB / RGBA / palette, not interlaced): enough for Terrarium tiles, whose
/// colours are numbers (no colour management).
enum PNG {
    struct Image {
        let width: Int, height: Int, channels: Int
        let pixels: [UInt8]
        let palette: [UInt8]
        func rgb(_ i: Int) -> (UInt8, UInt8, UInt8) {
            let o = i * channels
            switch channels {
            case 1 where !palette.isEmpty: let k = Int(pixels[o]) * 3; return (palette[k], palette[k + 1], palette[k + 2])
            case 1, 2: return (pixels[o], pixels[o], pixels[o])
            default: return (pixels[o], pixels[o + 1], pixels[o + 2])
            }
        }
        /// Whether the i-th pixel is fully opaque (always, without an alpha channel).
        func isOpaque(_ i: Int) -> Bool { channels % 2 == 1 || pixels[i * channels + channels - 1] == 255 }
    }

    static func decode(_ data: Data) throws -> Image {
        let b = [UInt8](data)
        guard b.count > 8, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 else { throw DataError.message("not a PNG") }
        var i = 8
        var width = 0, height = 0, depth = 0, colour = 0, interlace = 0
        var idat: [UInt8] = []
        var palette: [UInt8] = []
        func be32(_ o: Int) -> Int { Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3]) }
        while i + 8 <= b.count {
            let len = be32(i)
            let type = String(decoding: b[(i + 4)..<(i + 8)], as: UTF8.self)
            let start = i + 8
            guard start + len <= b.count else { break }
            switch type {
            case "IHDR":
                width = be32(start); height = be32(start + 4); depth = Int(b[start + 8]); colour = Int(b[start + 9]); interlace = Int(b[start + 12])
            case "PLTE": palette = Array(b[start..<(start + len)])
            case "IDAT": idat += b[start..<(start + len)]
            case "IEND": i = b.count
            default: break
            }
            i = start + len + 4
        }
        guard depth == 8, interlace == 0 else { throw DataError.message("PNG: \(depth)-bit / interlaced not supported") }
        let channels: Int
        switch colour { case 0, 3: channels = 1; case 2: channels = 3; case 4: channels = 2; case 6: channels = 4
        default: throw DataError.message("PNG: colour type \(colour)") }
        let raw = try Inflate.zlib(idat)
        let stride = width * channels
        guard raw.count >= height * (stride + 1) else { throw DataError.message("PNG: short image data") }
        var out = [UInt8](repeating: 0, count: height * stride)
        for y in 0..<height {
            let f = raw[y * (stride + 1)]
            let src = y * (stride + 1) + 1, dst = y * stride
            for x in 0..<stride {
                let a = x >= channels ? Int(out[dst + x - channels]) : 0
                let up = y > 0 ? Int(out[dst - stride + x]) : 0
                let c = x >= channels && y > 0 ? Int(out[dst - stride + x - channels]) : 0
                let v = Int(raw[src + x])
                let r: Int
                switch f {
                case 0: r = v
                case 1: r = v + a
                case 2: r = v + up
                case 3: r = v + (a + up) / 2
                case 4:
                    let p = a + up - c, pa = abs(p - a), pb = abs(p - up), pc = abs(p - c)
                    r = v + (pa <= pb && pa <= pc ? a : pb <= pc ? up : c)
                default: throw DataError.message("PNG: filter \(f)")
                }
                out[dst + x] = UInt8(truncatingIfNeeded: r)
            }
        }
        return Image(width: width, height: height, channels: channels, pixels: out, palette: palette)
    }
}

/// zlib / DEFLATE decompression (RFC 1950 / 1951), for PNG data on every platform without zlib bindings.
enum Inflate {
    struct BitReader {
        let b: [UInt8]
        var pos = 0, bit = 0
        mutating func bits(_ n: Int) throws -> Int {
            var v = 0
            for k in 0..<n {
                guard pos < b.count else { throw DataError.message("inflate: data ends early") }
                v |= Int((b[pos] >> bit) & 1) << k
                bit += 1
                if bit == 8 { bit = 0; pos += 1 }
            }
            return v
        }
        mutating func align() { if bit != 0 { bit = 0; pos += 1 } }
    }

    struct Huffman {
        var counts = [Int](repeating: 0, count: 16)
        var symbols: [Int] = []
        init(_ lengths: [Int]) {
            for l in lengths { counts[l] += 1 }
            counts[0] = 0
            var offs = [Int](repeating: 0, count: 16)
            for i in 1..<16 { offs[i] = offs[i - 1] + counts[i - 1] }
            symbols = [Int](repeating: 0, count: lengths.count)
            for (s, l) in lengths.enumerated() where l != 0 { symbols[offs[l]] = s; offs[l] += 1 }
        }
        func decode(_ r: inout BitReader) throws -> Int {
            var code = 0, first = 0, index = 0
            for len in 1..<16 {
                code |= try r.bits(1)
                let count = counts[len]
                if code - count < first { return symbols[index + (code - first)] }
                index += count; first += count; first <<= 1; code <<= 1
            }
            throw DataError.message("inflate: bad code")
        }
    }

    static let lBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    static let lExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    static let dBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    static let dExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    static func zlib(_ data: [UInt8]) throws -> [UInt8] {
        guard data.count > 2, (Int(data[0]) << 8 | Int(data[1])) % 31 == 0, data[0] & 0x0F == 8 else { throw DataError.message("inflate: not zlib") }
        return try raw(Array(data[2...]))
    }

    static func raw(_ data: [UInt8]) throws -> [UInt8] {
        var r = BitReader(b: data)
        var out: [UInt8] = []
        out.reserveCapacity(data.count * 4)
        var last = 0
        repeat {
            last = try r.bits(1)
            let type = try r.bits(2)
            switch type {
            case 0:
                r.align()
                guard r.pos + 4 <= data.count else { throw DataError.message("inflate: stored block") }
                let len = Int(data[r.pos]) | Int(data[r.pos + 1]) << 8
                r.pos += 4
                guard r.pos + len <= data.count else { throw DataError.message("inflate: stored block") }
                out += data[r.pos..<(r.pos + len)]
                r.pos += len
            case 1:
                var ll = [Int](repeating: 8, count: 288)
                for i in 144..<256 { ll[i] = 9 }
                for i in 256..<280 { ll[i] = 7 }
                try block(&r, &out, Huffman(ll), Huffman([Int](repeating: 5, count: 30)))
            case 2:
                let hlit = try r.bits(5) + 257, hdist = try r.bits(5) + 1, hclen = try r.bits(4) + 4
                let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
                var cl = [Int](repeating: 0, count: 19)
                for i in 0..<hclen { cl[order[i]] = try r.bits(3) }
                let ch = Huffman(cl)
                var lengths: [Int] = []
                while lengths.count < hlit + hdist {
                    let sym = try ch.decode(&r)
                    switch sym {
                    case 0..<16: lengths.append(sym)
                    case 16:
                        guard let prev = lengths.last else { throw DataError.message("inflate: repeat with no length") }
                        lengths += [Int](repeating: prev, count: 3 + (try r.bits(2)))
                    case 17: lengths += [Int](repeating: 0, count: 3 + (try r.bits(3)))
                    default: lengths += [Int](repeating: 0, count: 11 + (try r.bits(7)))
                    }
                }
                try block(&r, &out, Huffman(Array(lengths[0..<hlit])), Huffman(Array(lengths[hlit..<(hlit + hdist)])))
            default: throw DataError.message("inflate: bad block type")
            }
        } while last == 0
        return out
    }

    static func block(_ r: inout BitReader, _ out: inout [UInt8], _ lit: Huffman, _ dist: Huffman) throws {
        while true {
            let sym = try lit.decode(&r)
            if sym < 256 { out.append(UInt8(sym)); continue }
            if sym == 256 { return }
            let li = sym - 257
            guard li < lBase.count else { throw DataError.message("inflate: bad length") }
            let len = lBase[li] + (try r.bits(lExtra[li]))
            let di = try dist.decode(&r)
            guard di < dBase.count else { throw DataError.message("inflate: bad distance") }
            let d = dBase[di] + (try r.bits(dExtra[di]))
            guard d <= out.count else { throw DataError.message("inflate: distance too far") }
            let start = out.count - d
            for k in 0..<len { out.append(out[start + k]) }
        }
    }
}
