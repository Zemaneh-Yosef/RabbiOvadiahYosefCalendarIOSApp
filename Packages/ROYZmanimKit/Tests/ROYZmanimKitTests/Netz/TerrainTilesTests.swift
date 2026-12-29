import XCTest
@testable import ROYZmanimKit

/// The tile fetcher's rules (the Android app's TerrainTiles, commit d54c282): the server's tiles under the horizon's terrain
/// version, AWS for what the server will never have (remembered) or hasn't built yet (this render only, marked incomplete),
/// imagery from EOX, everything cached on disk.
final class TerrainTilesTests: XCTestCase {
    /// Answers by URL; records what was asked.
    final class FakeTransport: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var asked: [String] = []
        let answer: @Sendable (String) throws -> HTTPResponse
        init(_ answer: @escaping @Sendable (String) throws -> HTTPResponse) { self.answer = answer }
        func get(_ url: String, headers: [String: String], timeout: TimeInterval) async throws -> HTTPResponse {
            record(url)
            return try answer(url)
        }
        private func record(_ url: String) { lock.lock(); asked.append(url); lock.unlock() }
        func count(_ part: String) -> Int { lock.lock(); defer { lock.unlock() }; return asked.filter { $0.contains(part) }.count }
    }

    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("netz-tiles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    let k = TileKey(12, 2449, 1666)
    let server = "https://example.test/selfhost"

    func tiles(_ t: FakeTransport, key: String? = "abc_def", imagery: ImageryDecoder? = nil) -> TerrainTiles {
        TerrainTiles(cacheDirectory: dir, serverURL: server, terrainKey: key, transport: t, decodeImagery: imagery)
    }

    static func ok(_ m: Double) -> HTTPResponse { HTTPResponse(status: 200, body: terrariumPNG(m)) }
    static func notFound(pending: Bool) -> HTTPResponse {
        HTTPResponse(status: 404, body: Data((pending ? #"{"error":"not built","pending":true}"# : #"{"error":"no data"}"#).utf8))
    }

    func testServerTileIsVersionedAndCached() async throws {
        let t = FakeTransport { url in url.contains("/v1/terrain-tiles/") ? Self.ok(812.25) : Self.ok(-5) }
        let h = try await XCTUnwrapAsync(await tiles(t).heights(k))
        XCTAssertEqual(TileMath.unpackHeight(h[0]), 812.25)
        XCTAssertEqual(t.asked, ["\(server)/v1/terrain-tiles/12/2449/1666.png?v=abc_def"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("netz-tiles/dem-server/v-abc_def/12/2449/1666.png").path))

        // offline next time: from the disk
        let offline = FakeTransport { _ in throw DataError.offline }
        let again = try await XCTUnwrapAsync(await tiles(offline).heights(k))
        XCTAssertEqual(TileMath.unpackHeight(again[0]), 812.25)
        XCTAssertEqual(offline.asked, [])
        // unversioned (no horizon): the latest tiles, asked for without ?v=
        let latest = FakeTransport { _ in Self.ok(1) }
        _ = await tiles(latest, key: nil).heights(k)
        XCTAssertEqual(latest.asked, ["\(server)/v1/terrain-tiles/12/2449/1666.png"])
    }

    func testPendingTileComesFromAwsThisTimeOnly() async throws {
        let t = FakeTransport { url in url.contains("/v1/terrain-tiles/") ? Self.notFound(pending: true) : Self.ok(-5) }
        let source = tiles(t)
        let f = try await XCTUnwrapAsync(await source.prefetch(heights: [k], imagery: []))
        XCTAssertEqual(TileMath.unpackHeight(f.heights[k]![0]), 0, "AWS's sea bed laid at sea level")
        XCTAssertFalse(f.complete, "worth redrawing once the server has it")
        XCTAssertEqual(t.count("s3.amazonaws.com/elevation-tiles-prod/terrarium/12/2449/1666.png"), 1)
        // asked again next time
        let next = FakeTransport { _ in Self.ok(700) }
        let h = try await XCTUnwrapAsync(await tiles(next).heights(k))
        XCTAssertEqual(TileMath.unpackHeight(h[0]), 700)
        XCTAssertEqual(next.count("/v1/terrain-tiles/"), 1)
    }

    func testTileTheServerWillNeverHaveIsRemembered() async throws {
        let t = FakeTransport { url in url.contains("/v1/terrain-tiles/") ? Self.notFound(pending: false) : Self.ok(42) }
        let f = try await XCTUnwrapAsync(await tiles(t).prefetch(heights: [k], imagery: []))
        XCTAssertTrue(f.complete, "the server's answer, not a stand-in")
        XCTAssertEqual(TileMath.unpackHeight(f.heights[k]![0]), 42)
        // not asked again (for a week): AWS's cached copy
        let next = FakeTransport { _ in Self.ok(1) }
        let h = try await XCTUnwrapAsync(await tiles(next).heights(k))
        XCTAssertEqual(TileMath.unpackHeight(h[0]), 42)
        XCTAssertEqual(next.asked, [])
    }

    func testUnreachableServerIsSkippedAfterThreeFailures() async throws {
        let keys = (0..<8).map { TileKey(12, 2449 + $0, 1666) }
        let t = FakeTransport { url in
            if url.contains("/v1/terrain-tiles/") { throw DataError.offline }
            return Self.ok(3)
        }
        let source = tiles(t)
        for key in keys { _ = await source.heights(key) }
        XCTAssertEqual(t.count("/v1/terrain-tiles/"), 3)
        XCTAssertEqual(t.count("amazonaws"), 8)
        let f = try await XCTUnwrapAsync(await source.prefetch(heights: keys, imagery: []))
        XCTAssertFalse(f.complete)
    }

    func testZoomsTheServerDoesNotServeComeFromAws() async throws {
        let t = FakeTransport { _ in Self.ok(5) }
        _ = await tiles(t).heights(TileKey(7, 76, 52))
        XCTAssertEqual(t.asked, ["https://s3.amazonaws.com/elevation-tiles-prod/terrarium/7/76/52.png"])
    }

    func testOtherTerrainVersionsAreDropped() async throws {
        let old = dir.appendingPathComponent("netz-tiles/dem-server/v-old/12/1/1.png")
        let latest = dir.appendingPathComponent("netz-tiles/dem-server/latest/12/1/1.png")
        for f in [old, latest] {
            try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.terrariumPNG(1).write(to: f)
        }
        _ = await tiles(FakeTransport { _ in Self.ok(2) }).heights(k)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: latest.path))
    }

    /// A tile read once is kept decoded in memory for the app: the next render (another TerrainTiles) neither reads nor decodes it again.
    func testDecodedTilesAreKeptInMemory() async throws {
        final class Counter: @unchecked Sendable { private let l = NSLock(); private var n = 0; func hit() { l.lock(); n += 1; l.unlock() }; var count: Int { l.lock(); defer { l.unlock() }; return n } }
        let t = FakeTransport { url in url.contains("/v1/terrain-tiles/") ? Self.ok(512) : Self.ok(-5) }
        let first = try await XCTUnwrapAsync(await tiles(t).heights(k))
        XCTAssertEqual(TileMath.unpackHeight(first[0]), 512)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("netz-tiles/dem-server/v-abc_def/12/2449/1666.png"))
        let offline = FakeTransport { _ in throw DataError.offline }
        let again = try await XCTUnwrapAsync(await tiles(offline).heights(k))
        XCTAssertEqual(TileMath.unpackHeight(again[0]), 512)
        XCTAssertEqual(offline.asked, [], "neither asked for nor read from disk again")
        // another terrain version is another tile
        let other = FakeTransport { _ in Self.ok(9) }
        let o = try await XCTUnwrapAsync(await tiles(other, key: "other").heights(k))
        XCTAssertEqual(TileMath.unpackHeight(o[0]), 9)
        // imagery: decoded once, kept after its file is gone
        let decodes = Counter()
        let decoder: ImageryDecoder = { _ in decodes.hit(); return [UInt32](repeating: 0xFF336699, count: 65536) }
        let img = FakeTransport { _ in HTTPResponse(status: 200, body: Data([0xFF, 0xD8])) }
        let ik = TileKey(13, 4898, 3332)
        _ = await tiles(img, imagery: decoder).imagery(ik)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("netz-tiles/img/13/4898/3332.jpg"))
        let kept = await tiles(offline, imagery: decoder).imagery(ik)
        XCTAssertNotNil(kept)
        XCTAssertEqual(decodes.count, 1, "not decoded again")
    }

    func testImageryUrlAndDecoding() async throws {
        let t = FakeTransport { _ in HTTPResponse(status: 200, body: Data([0xFF, 0xD8])) }
        let decoder: ImageryDecoder = { _ in [UInt32](repeating: 0xFF336699, count: 65536) }
        let source = tiles(t, imagery: decoder)
        let p = try await XCTUnwrapAsync(await source.imagery(TileKey(13, 4898, 3332)))
        XCTAssertEqual(TileMath.unpackColour(p[0]), TileMath.unpackColour(TileMath.packColours([0xFF336699])[0]))
        XCTAssertEqual(t.asked, ["https://tiles.maps.eox.at/wmts/1.0.0/s2cloudless_3857/default/g/13/3332/4898.jpg"])
        let tooFine = await source.imagery(TileKey(14, 1, 1))
        XCTAssertNil(tooFine, "no imagery finer than zoom 13")
        let undecoded = await tiles(t).imagery(TileKey(13, 1, 1))
        XCTAssertNil(undecoded, "no decoder, no imagery")
    }

    func testGroundHeightReadsItsPixel() async throws {
        let t = FakeTransport { _ in Self.ok(754.5) }
        let g = await tiles(t).groundHeight(lat: 31.778, lon: 35.235)
        XCTAssertEqual(g, 754.5)
        XCTAssertEqual(t.asked, ["\(server)/v1/terrain-tiles/14/9795/6665.png?v=abc_def"])
    }

    // MARK: The ground height and where it came from (Android c0a05ef)

    func testGroundFromTheServerIsMarkedSo() async throws {
        let t = FakeTransport { url in url.contains("/v1/terrain-tiles/") ? Self.ok(754.5) : Self.ok(1) }
        let g = await tiles(t).ground(lat: 31.778, lon: 35.235)
        XCTAssertEqual(g, TerrainTiles.Ground(metres: 754.5, fromServer: true))
        XCTAssertEqual(t.count("amazonaws"), 0)
    }

    func testGroundWhileTheServerIsComputingIsAwsWithItsEstimate() async throws {
        let t = FakeTransport { url in
            url.contains("/v1/terrain-tiles/")
                ? HTTPResponse(status: 503, body: Data(#"{"error":"computing","computing":true,"etaS":240,"retryAfterS":30}"#.utf8))
                : Self.ok(-3)
        }
        let g = await tiles(t).ground(lat: 31.778, lon: 35.235)
        XCTAssertEqual(g, TerrainTiles.Ground(metres: 0, fromServer: false, serverEtaS: 240, retryAfterS: 30), "AWS's sea bed at 0")
        XCTAssertEqual(t.count("/v1/terrain-tiles/"), 1)
        XCTAssertEqual(t.count("amazonaws"), 1)
    }

    /// A damaged or empty height tile of the server's, or one with an impossible height, isn't believed: AWS's is used, and its own
    /// empty pixels aren't taken for the sea (the website's ground-height.test.mjs).
    func testAPixelWithNoHeightIsNotTheGround() async throws {
        let isServer: @Sendable (String) -> Bool = { $0.contains("/v1/terrain-tiles/") }
        let bad: [(String, Data)] = [("broken", Data("broken".utf8)), ("too small", Self.pixelPNG([128, 42, 0, 255], side: 1)),
                                     ("not opaque", Self.pixelPNG([128, 0, 0, 0])), ("empty", Self.pixelPNG([0, 0, 0, 255])),
                                     ("too high", Self.pixelPNG([255, 255, 255, 255]))]
        for (n, (what, body)) in bad.enumerated() {
            let lat = 31.0 + Double(n) // another tile each time (decoded tiles are kept in memory)
            let t = FakeTransport { isServer($0) ? HTTPResponse(status: 200, body: body) : Self.ok(42.5) }
            let g = await tiles(t).ground(lat: lat, lon: 35.235)
            XCTAssertEqual(g, TerrainTiles.Ground(metres: 42.5, fromServer: false), what)
            let env = DataEnvironment(transport: t)
            let h = try await GroundHeight.fetch(env, lat: lat, lon: 35.235)
            XCTAssertEqual(h, 42.5, what)

            let neither = FakeTransport { _ in HTTPResponse(status: 200, body: body) }
            let none = await tiles(neither, key: "other").ground(lat: lat + 10, lon: 35.235)
            XCTAssertNil(none, what)
        }
        // land below sea level is kept
        let low = FakeTransport { isServer($0) ? Self.ok(-430.5) : Self.ok(1) }
        let deadSea = await tiles(low).ground(lat: 31.2, lon: 35.36)
        XCTAssertEqual(deadSea, TerrainTiles.Ground(metres: -430.5, fromServer: true))
    }

    /// A tile of one RGBA pixel.
    static func pixelPNG(_ rgba: [UInt8], side: Int = 256) -> Data {
        var raw: [UInt8] = []
        for _ in 0..<side { raw.append(0); for _ in 0..<side { raw += rgba } }
        return png(width: side, height: side, colourType: 6, raw: raw)
    }

    func testGroundWithTheServerUnreachableIsAwsWithoutAnEstimate() async throws {
        let t = FakeTransport { url in
            if url.contains("/v1/terrain-tiles/") { throw DataError.offline }
            return Self.ok(321)
        }
        let g = await tiles(t).ground(lat: 31.778, lon: 35.235)
        XCTAssertEqual(g, TerrainTiles.Ground(metres: 321, fromServer: false))
        // neither answers (a place with no tile on disk): nil, so nothing is stored
        let none = FakeTransport { _ in throw DataError.offline }
        let nothing = await tiles(none).ground(lat: 40.7, lon: -74.0)
        XCTAssertNil(nothing)
    }

    /// Whether the server answered the last tile request: an answer (a tile, a 404, busy making it) is; no answer or a
    /// server error isn't; nil when no request was made (Android 66a82ca's TerrainTiles.serverReached).
    func testServerReachedFollowsTheLastAnswer() async throws {
        let busy = FakeTransport { url in
            url.contains("/v1/terrain-tiles/")
                ? HTTPResponse(status: 503, body: Data(#"{"error":"computing","computing":true,"etaS":240,"retryAfterS":30}"#.utf8))
                : Self.ok(1)
        }
        let a = tiles(busy)
        XCTAssertNil(a.serverReached)
        _ = await a.ground(lat: 31.778, lon: 35.235)
        XCTAssertEqual(a.serverReached, true)
        let broken = FakeTransport { url in url.contains("/v1/terrain-tiles/") ? HTTPResponse(status: 500, body: Data()) : Self.ok(1) }
        let b = tiles(broken)
        _ = await b.ground(lat: 40.7, lon: -74.0)
        XCTAssertEqual(b.serverReached, false)
        let offline = FakeTransport { url in if url.contains("/v1/terrain-tiles/") { throw DataError.offline }; return Self.ok(1) }
        let c = tiles(offline)
        _ = await c.ground(lat: 48.85, lon: 2.35)
        XCTAssertEqual(c.serverReached, false)
    }

    // MARK: A Terrarium PNG of one height (RGB, stored deflate blocks)

    static func terrariumPNG(_ m: Double) -> Data {
        let v = m + 32768
        let r = UInt8(Int(v / 256)), g = UInt8(Int(v) % 256), b = UInt8(Int(((v - v.rounded(.down)) * 256).rounded(.down)))
        var raw: [UInt8] = []
        for _ in 0..<256 { raw.append(0); for _ in 0..<256 { raw += [r, g, b] } }
        return png(width: 256, height: 256, colourType: 2, raw: raw)
    }

    static func png(width: Int, height: Int, colourType: UInt8, raw: [UInt8]) -> Data {
        func be32(_ x: UInt32) -> [UInt8] { [UInt8(x >> 24), UInt8(x >> 16 & 0xFF), UInt8(x >> 8 & 0xFF), UInt8(x & 0xFF)] }
        func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
            let t = Array(type.utf8)
            return be32(UInt32(body.count)) + t + body + be32(crc32(t + body))
        }
        var z: [UInt8] = [0x78, 0x01]
        var i = 0
        repeat {
            let n = min(65535, raw.count - i)
            let last: UInt8 = i + n >= raw.count ? 1 : 0
            z += [last, UInt8(n & 0xFF), UInt8(n >> 8), UInt8(~n & 0xFF), UInt8((~n >> 8) & 0xFF)] + raw[i..<(i + n)]
            i += n
        } while i < raw.count
        var a: UInt32 = 1, b: UInt32 = 0
        for x in raw { a = (a + UInt32(x)) % 65521; b = (b + a) % 65521 }
        z += be32(b << 16 | a)
        let ihdr = be32(UInt32(width)) + be32(UInt32(height)) + [8, colourType, 0, 0, 0]
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", ihdr) + chunk("IDAT", z) + chunk("IEND", []))
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes {
            c ^= UInt32(b)
            for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        }
        return ~c
    }
}
