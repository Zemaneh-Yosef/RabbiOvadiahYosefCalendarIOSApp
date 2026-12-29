// TerrainTiles.swift — the terrain (Terrarium DEM) and satellite (Sentinel-2 cloudless) tiles a panorama is drawn from,
// with a cache on disk so a second visit works offline (the Android app's classes/netz/TerrainTiles.kt, commit d54c282).
//
// Heights come from the refraction server's /v1/terrain-tiles (the heights its horizons are computed from), asked for and
// kept under the terrain version of the horizon being drawn, else from the AWS Terrain Tiles; imagery from EOX's
// Sentinel-2 cloudless mosaic. Decoded tiles are packed in 16 bits (128 KB each): a render holds a few hundred at once.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import ImageIO
#endif

/// The tiles a render asked for (missing ones are absent). `complete`: every height in the server's zooms came from the
/// server (none from AWS because the server was slow or unreachable), so the picture needs no redraw.
public struct FetchedTiles: Sendable {
    public var heights: [TileKey: [UInt16]]
    public var imagery: [TileKey: [UInt16]]
    public var complete: Bool
    public init(heights: [TileKey: [UInt16]], imagery: [TileKey: [UInt16]], complete: Bool = true) {
        self.heights = heights; self.imagery = imagery; self.complete = complete
    }
}

/// Where a panorama's tiles come from (TerrainTiles; tests give their own).
public protocol PanoramaTileSource: Sendable {
    /// The tiles, packed (TileMath); nil when cancelled.
    func prefetch(heights: [TileKey], imagery: [TileKey]) async -> FetchedTiles?
}

/// Decodes an imagery tile (JPEG) to 256 x 256 opaque 0xAARRGGBB pixels, rows north to south; nil when it can't.
public typealias ImageryDecoder = @Sendable (Data) -> [UInt32]?

public final class TerrainTiles: PanoramaTileSource, @unchecked Sendable {
    public static let maxImageryZoom = 13
    /// The zooms the server's /v1/terrain-tiles serves.
    static let serverZooms = 8...14
    static let poolSize = 6
    static let maxFails = 3
    static let cacheCapBytes: Int64 = 150 * 1024 * 1024
    /// How long a tile the server said it will never have is taken from AWS without asking it again.
    static let noneKeepS: TimeInterval = 7 * 24 * 3600
    /// A tile the server hasn't built yet can take it well over a normal wait to answer.
    static let serverTimeoutS: TimeInterval = 20
    static let awsTimeoutS: TimeInterval = 10
    static let imageryTimeoutS: TimeInterval = 8
    static let awsTerrarium = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium"
    static let imageryURL = "https://tiles.maps.eox.at/wmts/1.0.0/s2cloudless_3857/default/g"

    let root: URL
    let server: String
    let terrainKey: String?
    let transport: HTTPTransport
    let decodeImagery: ImageryDecoder?
    let userAgent: String
    let now: @Sendable () -> Double
    let demServerDir: String

    private let lock = NSLock()
    private var serverFails = 0
    private var imageryFails = 0
    private var substituted = false
    /// The last 503 "computing" the server answered for a height tile: its etaS and retryAfterS (nil: none).
    private var serverEtaS: Int? = nil
    private var serverRetryAfterS: Int? = nil
    private var lastServerReached: Bool? = nil

    /// Whether the refraction server answered the last tile request made to it (busy making the tile counts as an answer);
    /// nil when none was made (e.g. the tile was on disk). The elevation setting's default falls back while it isn't reached.
    public var serverReached: Bool? { locked { lastServerReached } }
    private var trimmed = false
    private var pruned = false

    /// - Parameters:
    ///   - cacheDirectory: where the tiles are kept (a "netz-tiles" folder is made in it).
    ///   - terrainKey: the terrain the drawn horizon was built from (``SunriseVantage/terrainKey(_:)``): the server's tiles
    ///     are asked for and kept under it, and other versions are dropped; nil: the latest tiles, unversioned.
    ///   - decodeImagery: JPEG decoding; default ImageIO where there is one. nil: no imagery (hillshaded heights only).
    public init(cacheDirectory: URL, serverURL: String = DataEnvironment.defaultServer, terrainKey: String? = nil,
                transport: HTTPTransport = TerrainTiles.sharedTransport, decodeImagery: ImageryDecoder? = TerrainTiles.platformDecoder,
                userAgent: String = "ROYZmanimKit (Zemaneh Yosef iOS)", now: @escaping @Sendable () -> Double = DataEnvironment.systemClock) {
        root = cacheDirectory.appendingPathComponent("netz-tiles", isDirectory: true)
        server = serverURL.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        self.terrainKey = terrainKey
        self.transport = transport
        self.decodeImagery = decodeImagery
        self.userAgent = userAgent
        self.now = now
        demServerDir = "dem-server/" + (terrainKey.map { "v-\($0)" } ?? "latest")
    }

    /// One session for every render, so tile downloads reuse their connections.
    public static let sharedTransport: HTTPTransport = URLSessionTransport(session: URLSession(configuration: {
        let c = URLSessionConfiguration.ephemeral
        c.httpMaximumConnectionsPerHost = poolSize
        return c
    }()))

    // MARK: Fetching

    public func prefetch(heights: [TileKey], imagery: [TileKey]) async -> FetchedTiles? {
        enum Got { case height(TileKey, [UInt16]?), image(TileKey, [UInt16]?) }
        var jobs: [(TileKey, Bool)] = heights.map { ($0, true) } + imagery.map { ($0, false) }
        jobs.reverse()                                  // popped from the end: heights first
        var h: [TileKey: [UInt16]] = [:], p: [TileKey: [UInt16]] = [:]
        await withTaskGroup(of: Got.self) { group in
            func next() -> Bool {
                guard let (k, isHeight) = jobs.popLast() else { return false }
                group.addTask { [self] in
                    if Task.isCancelled { return isHeight ? .height(k, nil) : .image(k, nil) }
                    return isHeight ? .height(k, await self.heights(k)) : .image(k, await self.imagery(k))
                }
                return true
            }
            for _ in 0..<Self.poolSize { if !next() { break } }
            for await got in group {
                switch got {
                case .height(let k, let t?): h[k] = t
                case .image(let k, let t?): p[k] = t
                default: break
                }
                if !Task.isCancelled { _ = next() }
            }
        }
        if Task.isCancelled { return nil }
        return FetchedTiles(heights: h, imagery: p, complete: !locked { substituted })
    }

    /// 256 x 256 heights (packed, rows north to south): the server's tile of this terrain version (cached, else downloaded);
    /// a tile the server will never have (a 404 without "pending", remembered for a week) or a zoom it doesn't serve comes
    /// from AWS. A "pending" 404, or the server slow or unreachable, uses AWS's for this render only and marks it incomplete.
    /// `serverOnly`: never AWS (nil instead), so the caller knows the height is not the server's (`ground`).
    public func heights(_ k: TileKey, serverOnly: Bool = false) async -> [UInt16]? {
        pruneOldVersions()
        if Self.serverZooms.contains(k.z) {
            let png = file(demServerDir, k, "png")
            if let t = recalled(png) ?? readDem(png, clampSea: false) { return t }
            let none = file(demServerDir, k, "none")
            let never = fresh(none, Self.noneKeepS)
            if !never && locked({ serverFails }) < Self.maxFails {
                let v = terrainKey.map { "?v=\($0)" } ?? ""
                let r = await get("\(server)/v1/terrain-tiles/\(k.z)/\(k.x)/\(k.y).png\(v)", Self.serverTimeoutS, counting: \.serverFails)
                locked { lastServerReached = (200..<500).contains(r.status) || r.computing }// Android: busy making the tile is reached too
                if r.computing { locked { serverEtaS = r.etaS; serverRetryAfterS = r.retryAfterS } }
                if let body = r.body, let t = Self.decodeDem(body, clampSea: false) {
                    write(png, body)
                    remember(png, t)
                    return t
                }
                if r.status == 404 && !r.pending { write(none, Data()) } else { locked { substituted = true } }
            } else if !never {
                locked { substituted = true }
            }
        }
        return serverOnly ? nil : await awsHeights(k)
    }

    /// The AWS Terrain Tiles' tile (cached, else downloaded), the sea bed flattened to 0.
    private func awsHeights(_ k: TileKey) async -> [UInt16]? {
        let aws = file("dem-aws", k, "png")
        if let t = recalled(aws) ?? readDem(aws, clampSea: true) { return t }
        let r = await get("\(Self.awsTerrarium)/\(k.z)/\(k.x)/\(k.y).png", Self.awsTimeoutS, counting: nil)
        guard let body = r.body, let t = Self.decodeDem(body, clampSea: true) else { return nil }
        write(aws, body)
        remember(aws, t)
        return t
    }

    /// 256 x 256 pixels of the Sentinel-2 cloudless mosaic (zoom <= 13), packed RGB565.
    public func imagery(_ k: TileKey) async -> [UInt16]? {
        guard k.z <= Self.maxImageryZoom, let decode = decodeImagery else { return nil }
        let f = file("img", k, "jpg")
        if let t = recalled(f) { return t }
        if let d = try? Data(contentsOf: f) {
            if let px = decode(d), px.count == TileMath.tile * TileMath.tile { return remember(f, TileMath.packColours(px)) }
            try? FileManager.default.removeItem(at: f)
        }
        guard locked({ imageryFails }) < Self.maxFails else { return nil }
        let r = await get("\(Self.imageryURL)/\(k.z)/\(k.y)/\(k.x).jpg", Self.imageryTimeoutS, counting: \.imageryFails)
        guard let body = r.body, let px = decode(body), px.count == TileMath.tile * TileMath.tile else { return nil }
        write(f, body)
        return remember(f, TileMath.packColours(px))
    }

    /// A ground height (m above sea level) and whether it came from the refraction server (else AWS, a stand-in). With AWS's,
    /// when the server was making the tile: about how long it said that takes (`serverEtaS`) and when to ask again
    /// (`retryAfterS`), in seconds.
    public struct Ground: Sendable, Equatable {
        public var metres: Double
        public var fromServer: Bool
        public var serverEtaS: Int? = nil
        public var retryAfterS: Int? = nil
        public init(metres: Double, fromServer: Bool, serverEtaS: Int? = nil, retryAfterS: Int? = nil) {
            self.metres = metres; self.fromServer = fromServer; self.serverEtaS = serverEtaS; self.retryAfterS = retryAfterS
        }
    }

    /// `ground`'s height alone (server, else AWS): the eye's height when the horizon set gives none.
    public func groundHeight(lat: Double, lon: Double) async -> Double? { await ground(lat: lat, lon: lon)?.metres }

    /// The ground height at a point from the refraction server's terrain tiles (the heights its horizons, and so the sunrise
    /// and sunset base levels, are computed from), the zoom-14 tile under it. When the server has no tile or can't be reached,
    /// the AWS Terrain Tiles stand in (`fromServer` false, the sea at 0): a value a few metres off beats none (sea level), but
    /// it should be asked of the server again later. A pixel that holds no height counts as no tile. nil when neither has one
    /// (Android c0a05ef).
    public func ground(lat: Double, lon: Double) async -> Ground? {
        let p = TileMath.pixel(lat: lat, lon: lon, zoom: 14)
        if let t = await heights(p.key, serverOnly: true), t[p.index] != TileMath.noHeight {
            return Ground(metres: Double(TileMath.unpackHeight(t[p.index])), fromServer: true)
        }
        guard let t = await awsHeights(p.key), t[p.index] != TileMath.noHeight else { return nil }
        let (eta, retry) = locked { (serverEtaS, serverRetryAfterS) }
        return Ground(metres: Double(TileMath.unpackHeight(t[p.index])), fromServer: false, serverEtaS: eta, retryAfterS: retry)
    }

    // MARK: Plumbing

    struct Answer {
        var body: Data?; var status: Int; var pending = false
        var etaS: Int? = nil, retryAfterS: Int? = nil
        /// A 503 "computing": the server is making the tile now (its terrain fetched or built), ready in about `etaS`.
        var computing: Bool { retryAfterS != nil }
    }

    /// A download: its body on a 200, its status (0 when none came), and an error answer's "pending" (will be there later).
    /// `counting`: the host's consecutive failures to answer, reset by any answer, so a dead host is skipped quickly.
    private func get(_ url: String, _ timeout: TimeInterval, counting: ReferenceWritableKeyPath<TerrainTiles, Int>?) async -> Answer {
        do {
            let r = try await transport.get(url, headers: ["User-Agent": userAgent], timeout: timeout)
            if let c = counting { locked { self[keyPath: c] = 0 } }
            if r.status == 200 { return Answer(body: r.body, status: 200) }
            let body = try? r.json()
            if r.status == 503, body?["computing"]?.truthy == true {
                let eta = body?["etaS"]?.number.map { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
                let retry = body?["retryAfterS"]?.number.map { Int($0) }.flatMap { $0 > 0 ? $0 : nil } ?? 15
                return Answer(body: nil, status: r.status, etaS: eta, retryAfterS: retry)
            }
            return Answer(body: nil, status: r.status, pending: body?["pending"]?.truthy ?? false)
        } catch {
            if let c = counting { locked { self[keyPath: c] += 1 } }
            return Answer(body: nil, status: 0)
        }
    }

    static func decodeDem(_ data: Data, clampSea: Bool) -> [UInt16]? {
        guard let img = try? PNG.decode(data) else { return nil }
        return TileMath.terrarium(img, clampSea: clampSea)
    }

    private func readDem(_ f: URL, clampSea: Bool) -> [UInt16]? {
        guard let d = try? Data(contentsOf: f) else { return nil }
        if let t = Self.decodeDem(d, clampSea: clampSea) { return remember(f, t) }
        try? FileManager.default.removeItem(at: f)
        return nil
    }

    // MARK: Decoded tiles kept in memory

    /// How many decoded tiles (128 KB each) are kept in memory: a full panorama reads about 50.
    static let decodedKept = 160

    /// The last `decodedKept` tiles read or downloaded, decoded, by their file (its path names the source, the terrain
    /// version, the zoom and the tile), for the whole app: a redraw (other air, the server's tiles replacing AWS's, the screen
    /// opened again) reads them from here, not from disk and the decoder again. A file's tile never changes (a new terrain
    /// version has its own folder), and tiles are never changed once decoded.
    private final class DecodedTiles: @unchecked Sendable {
        private let lock = NSLock()
        private var tiles: [String: [UInt16]] = [:]
        private var order: [String] = []     // least recently used first

        func get(_ path: String) -> [UInt16]? {
            lock.lock(); defer { lock.unlock() }
            guard let t = tiles[path] else { return nil }
            if let i = order.lastIndex(of: path) { order.remove(at: i); order.append(path) }
            return t
        }

        func put(_ path: String, _ tile: [UInt16]) {
            lock.lock(); defer { lock.unlock() }
            if tiles.updateValue(tile, forKey: path) != nil, let i = order.lastIndex(of: path) { order.remove(at: i) }
            order.append(path)
            while order.count > TerrainTiles.decodedKept { tiles.removeValue(forKey: order.removeFirst()) }
        }
    }

    private static let decoded = DecodedTiles()

    private func recalled(_ f: URL) -> [UInt16]? { Self.decoded.get(f.path) }

    @discardableResult private func remember(_ f: URL, _ tile: [UInt16]) -> [UInt16] { Self.decoded.put(f.path, tile); return tile }

    func file(_ kind: String, _ k: TileKey, _ ext: String) -> URL {
        root.appendingPathComponent("\(kind)/\(k.z)/\(k.x)/\(k.y).\(ext)")
    }

    func fresh(_ f: URL, _ maxAge: TimeInterval) -> Bool {
        guard let at = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date else { return false }
        return now() / 1000 - at.timeIntervalSince1970 < maxAge
    }

    /// Atomic, so a half-written tile is never read back; best-effort. The first write of an instance trims the cache.
    private func write(_ dest: URL, _ data: Data) {
        do {
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: dest, options: .atomic)
        } catch { return }
        let first: Bool = locked { defer { trimmed = true }; return !trimmed }
        if first { trim() }
    }

    /// Once per instance, when the version is known: drop the server tiles of other terrain versions (and unversioned ones).
    private func pruneOldVersions() {
        guard terrainKey != nil else { return }
        let first: Bool = locked { defer { pruned = true }; return !pruned }
        guard first else { return }
        let dir = root.appendingPathComponent("dem-server", isDirectory: true)
        let keep = (demServerDir as NSString).lastPathComponent
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where name != keep {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// Drop the oldest tiles beyond the cache's cap (to 90% of it).
    func trim() {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]) else { return }
        var files: [(URL, Int64, Date)] = []
        var total: Int64 = 0
        for case let u as URL in e {
            guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  v.isRegularFile == true else { continue }
            let size = Int64(v.fileSize ?? 0)
            files.append((u, size, v.contentModificationDate ?? .distantPast))
            total += size
        }
        guard total > Self.cacheCapBytes else { return }
        for (u, size, _) in files.sorted(by: { $0.2 < $1.2 }) {
            if total <= Self.cacheCapBytes * 9 / 10 { break }
            if (try? fm.removeItem(at: u)) != nil { total -= size }
        }
    }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    // MARK: JPEG

    /// ImageIO's JPEG decoding where the platform has it (iOS, watchOS, macOS); nil elsewhere (no imagery).
    public static let platformDecoder: ImageryDecoder? = {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        return { data in
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
                  img.width == TileMath.tile, img.height == TileMath.tile else { return nil }
            let n = TileMath.tile
            var px = [UInt32](repeating: 0, count: n * n)
            let ok: Bool = px.withUnsafeMutableBytes { buf in
                guard let ctx = CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
                else { return false }
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
                return true
            }
            return ok ? px : nil
        }
        #else
        return nil
        #endif
    }()
}
