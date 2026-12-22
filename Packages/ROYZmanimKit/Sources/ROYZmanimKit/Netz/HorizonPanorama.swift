// HorizonPanorama.swift — the place's horizon toward the sunrise drawn from terrain tiles: a voxel-space renderer that
// marches a ray per image column over the heightmap, near to far, painting each newly seen span with the satellite colour
// (the Android app's classes/netz/HorizonPanorama.kt, commits a3c8dda and d54c282; the haze by the day's air, efee2b7).
// Angles are apparent, with standard air's refraction (k = 0.13) baked in, as the server picks its horizon points and as
// the Sun is drawn.

import Foundation

/// What to look at. `eyeM`: eye height above sea level, or nil = the ground under (lat, lon) + 1.8 m (the server's eye height, ChaiTables'). `horizon`: the
/// server's horizon from this point (its DEM points say how far the ridge is in each direction, so rays stop just past it
/// and the tiles behind it aren't downloaded). `terrainKey`: the terrain that horizon was built from (see TerrainTiles).
public struct PanoramaView: Hashable, Sendable {
    public var lat: Double, lon: Double
    public var eyeM: Double?
    /// Azimuth at the image's horizontal centre (deg east of north).
    public var headingDeg: Double
    /// The apparent altitude placed at y = horizonFraction * height.
    public var centreAltDeg: Double
    public var horizonFraction: Double
    public var hFovDeg: Double
    public var width: Int, height: Int
    public var horizon: [HorizonPoint]?
    public var terrainKey: String?
    /// The air at the sunrise: sets how far off the haze hides the terrain, how much and in what colour (see SkyAir).
    public var air: SkyAir

    public init(lat: Double, lon: Double, eyeM: Double?, headingDeg: Double, centreAltDeg: Double, horizonFraction: Double,
                hFovDeg: Double, width: Int, height: Int, horizon: [HorizonPoint]? = nil, terrainKey: String? = nil,
                air: SkyAir = .typical) {
        self.lat = lat; self.lon = lon; self.eyeM = eyeM; self.headingDeg = headingDeg; self.centreAltDeg = centreAltDeg
        self.horizonFraction = horizonFraction; self.hFovDeg = hFovDeg; self.width = width; self.height = height
        self.horizon = horizon; self.terrainKey = terrainKey; self.air = air
    }

    /// The pinhole's focal length (px).
    public var focal: Double { Double(width) / 2 / tan(hFovDeg * DEG / 2) }
    /// The y (px) of apparent altitude 0 straight ahead.
    var centreY: Double { horizonFraction * Double(height) + focal * tan(centreAltDeg * DEG) }

    /// Apparent azimuth / altitude (deg) to a pixel; nil behind the camera (89 degrees or more to a side).
    public func project(azDeg: Double, altDeg: Double) -> (x: Double, y: Double)? {
        let daz = Self.signedAz(azDeg - headingDeg)
        if abs(daz) >= 89 { return nil }
        let dr = daz * DEG
        let x = Double(width) / 2 + focal * tan(dr)
        let y = centreY - focal * tan(altDeg * DEG) / cos(dr)
        return x.isFinite && y.isFinite ? (x, y) : nil
    }

    /// The azimuth (deg east of north) seen at pixel column x.
    public func azimuth(atX x: Double) -> Double { headingDeg + atan((x - Double(width) / 2) / focal) / DEG }

    /// An azimuth difference in (-180, 180].
    static func signedAz(_ d: Double) -> Double {
        let a = d.truncatingRemainder(dividingBy: 360)
        return a > 180 ? a - 360 : a <= -180 ? a + 360 : a
    }
}

/// The terrain spans a render painted, so the haze can be redrawn for other air (PanoramaRenderer.retint): per column, bottom
/// to top as painted, (top row, unhazed colour, sample index) in `data`, column x's from start[x] until start[x + 1] (counted
/// in spans).
struct PanoramaSpans: Sendable {
    let data: [UInt32]
    let start: [Int]
}

/// A rendered terrain skyline with the projection it was drawn with, so the Sun can be placed in the same frame.
public struct Panorama: Sendable {
    public let view: PanoramaView
    /// width x height pixels, 0xAARRGGBB (premultiplied alike: every pixel is opaque or 0), rows top to bottom; the sky is 0.
    public let argb: [UInt32]
    /// Per column: y (px) of the top of the terrain; `height` where no terrain was hit.
    public let skylineY: [Float]
    /// Per column: the distance (m; 0 where none) and height (m above sea level) of the terrain at the skyline.
    public let ridgeDistM: [Float]
    public let ridgeHeightM: [Float]
    /// The eye height actually used (m above sea level).
    public let eyeM: Double
    /// All heights came from the server's terrain; false: some from AWS (the server slow or unreachable), worth redrawing.
    public let complete: Bool
    /// A quick rough picture (coarse heights, no imagery), shown until the real one is ready.
    public let preview: Bool
    /// What PanoramaRenderer.retint needs to redraw the haze for other air without tracing again (nil: not kept).
    let spans: PanoramaSpans?

    /// The terrain top (px) at x, interpolated, clamped to the image.
    public func skyline(atX x: Double) -> Double {
        let n = skylineY.count
        let t = max(0, min(Double(n - 1), x - 0.5))
        let i = Int(t), j = min(i + 1, n - 1), a = t - Double(i)
        return Double(skylineY[i]) * (1 - a) + Double(skylineY[j]) * a
    }

    /// The apparent altitude (deg) of the drawn ridge toward an azimuth; nil outside the image or where no terrain was hit.
    public func skylineAlt(azDeg: Double) -> Double? {
        guard let p = view.project(azDeg: azDeg, altDeg: 0), p.x >= 0, p.x <= Double(view.width) else { return nil }
        let y = skyline(atX: p.x)
        if y >= Double(view.height) - 0.5 { return nil }
        let daz = PanoramaView.signedAz(azDeg - view.headingDeg) * DEG
        return atan((view.centreY - y) * cos(daz) / view.focal) / DEG
    }

    /// The terrain point the drawn skyline is made of toward an azimuth: distance (m) and height (m above sea level).
    public func ridge(azDeg: Double) -> (distM: Double, heightM: Double)? {
        guard let p = view.project(azDeg: azDeg, altDeg: 0), p.x >= 0, p.x <= Double(view.width) else { return nil }
        let c = max(0, min(view.width - 1, Int(p.x)))
        return ridgeDistM[c] > 0 ? (Double(ridgeDistM[c]), Double(ridgeHeightM[c])) : nil
    }
}

public enum PanoramaRenderer {
    static let R = 6371008.8
    static let K = 0.13
    static let minD = 5.0
    static let maxD = 150_000.0
    static let earth = (r: 0xa8, g: 0x9a, b: 0x80)
    /// The finest height zoom of a preview render.
    static let previewZoom = 10
    /// The coarsest height zoom at the deciding ridge (z12: ~30 m pixels at 30 deg, the 1-arc-second data's spacing).
    static let ridgeZoom = 12
    /// The ridge band starts this fraction of the nearest ridge point's distance out.
    static let ridgeBand = 0.85

    /// The sample distances (m), the same for every column.
    static let distances: [Double] = {
        var out: [Double] = []
        var d = minD
        while d <= maxD { out.append(d); d = d * 1.006 + 2 }
        return out
    }()

    /// The panorama; nil when no terrain could be had (offline with nothing cached) or the task was cancelled.
    /// `preview`: a quick rough picture to show while the real one downloads: heights no finer than zoom 10, no imagery.
    /// `imagery`: false draws hillshaded heights only. `parallelism`: the cores the columns are shared out among (1: one
    /// thread, as a check that the picture is the same).
    public static func render(_ tiles: PanoramaTileSource, _ view: PanoramaView, preview: Bool = false, imagery: Bool = true,
                              parallelism: Int = ProcessInfo.processInfo.activeProcessorCount) async -> Panorama? {
        let w = view.width, h = view.height
        guard w > 0, h > 0 else { return nil }
        let lat0 = view.lat * DEG, lon0 = view.lon * DEG
        let cosLat = cos(lat0)
        let f = view.focal
        let hFovRad = view.hFovDeg * DEG
        let headingR = view.headingDeg * DEG
        let cy = view.centreY

        let dist = distances
        let n = dist.count
        var sinD = [Double](repeating: 0, count: n), cosD = sinD, curv = sinD
        var hazeI = [Int](repeating: 0, count: n), zH = hazeI, zRidge = hazeI, zI = hazeI
        // the haze over the terrain follows the visibility of the day's air (typical: 63% of 0.75 at 45 km, blue-grey)
        let hazeScaleM = view.air.hazeScaleM
        let hazeMax = view.air.hazeMax
        let hazeColour = view.air.hazeColour
        for i in 0..<n {
            let d = dist[i], dl = d / R
            sinD[i] = sin(dl); cosD[i] = cos(dl)
            curv[i] = d * d * (1 - K) / (2 * R)
            hazeI[i] = Int(min(hazeMax, 1 - exp(-d / hazeScaleM)) * 256)
            let footprint = d * hFovRad / Double(w)
            let z = Int((log(TileMath.equatorM * cosLat / (256 * footprint)) / log(2.0) + 0.5).rounded(.down))
            zH[i] = max(8, min(preview ? previewZoom : 14, z))
            zRidge[i] = preview ? zH[i] : max(8, min(14, max(z + 1, ridgeZoom)))
            zI[i] = max(8, min(TerrainTiles.maxImageryZoom, z))
        }

        // How far each column marches: past the server's ridge in that direction nothing shows above it, so the ray (and
        // the tiles under it) stop there. From ridgeFrom on the ray is near the ridge that decides the sunrise: heights are
        // read a zoom finer there (at least z12), so a peak isn't smoothed away and the drawn ridge is the one computed over.
        let reach = Reach(view.horizon)
        var samples = [Int](repeating: n, count: w), ridgeFrom = samples
        for x in 0..<w {
            let az = (headingR + atan((Double(x) + 0.5 - Double(w) / 2) / f)) / DEG
            samples[x] = min(n, sampleAt(dist, reach?.limitM(az) ?? maxD) + 1)
            if let near = reach?.nearM(az) { ridgeFrom[x] = sampleAt(dist, near * ridgeBand) }
        }

        // Pass 1: geometry only, to learn which tiles the rays touch. The columns are independent: they are shared out among
        // the cores in bands, each with its own ray and its own sets, merged after.
        var ray = Ray(sinLat: sin(lat0), cosLat: cosLat, lon0: lon0)
        var demSet = Set<TileKey>(), imgSet = Set<TileKey>()
        if view.eyeM == nil {
            ray.atObserver()
            demSet.insert(TileKey.at(14, ray.xf, ray.yf))
        }
        let wantImagery = imagery && !preview
        let start = ray
        guard let touched = await inBands(w, parallelism, { columns, stop -> (Set<TileKey>, Set<TileKey>) in
            var ray = start
            var demSet = Set<TileKey>(), imgSet = Set<TileKey>()
            for x in columns {
                if stop.isSet { break }
                let az = headingR + atan((Double(x) + 0.5 - Double(w) / 2) / f)
                let sa = sin(az), ca = cos(az)
                var lastH: TileKey? = nil, lastI: TileKey? = nil
                for i in 0..<samples[x] {
                    ray.step(sa, ca, sinD[i], cosD[i])
                    let zh = i >= ridgeFrom[x] ? zRidge[i] : zH[i]
                    let mh = Double(1 << zh) * 256
                    let pxh = ray.xf * mh, pyh = ray.yf * mh
                    let txLo = Int(pxh - 1) >> 8, txHi = Int(pxh + 1) >> 8, tyLo = Int(pyh - 1) >> 8, tyHi = Int(pyh + 1) >> 8
                    let edge = txLo != txHi || tyLo != tyHi
                    let sig = wrapped(zh, txLo, tyLo)
                    if edge || sig != lastH {
                        lastH = sig
                        demSet.insert(sig)
                        if edge {
                            demSet.insert(wrapped(zh, txHi, tyLo)); demSet.insert(wrapped(zh, txLo, tyHi)); demSet.insert(wrapped(zh, txHi, tyHi))
                        }
                    }
                    guard wantImagery else { continue }
                    let ki = TileKey.at(zI[i], ray.xf, ray.yf)
                    if ki != lastI { lastI = ki; imgSet.insert(ki) }
                }
            }
            return (demSet, imgSet)
        }) else { return nil }
        for (d, i) in touched { demSet.formUnion(d); imgSet.formUnion(i) }

        guard let fetched = await tiles.prefetch(heights: Array(demSet), imagery: Array(imgSet)), !fetched.heights.isEmpty,
              !Task.isCancelled else { return nil }
        let field = Field(fetched)

        let eye: Double
        if let e = view.eyeM { eye = e } else {
            ray.atObserver()
            eye = Double(field.height(14, ray.xf, ray.yf)) + 1.8
        }

        // Pass 2: march front to back with a y-buffer; in bands on all cores, as pass 1: each column writes only its own pixels,
        // and each band reads the tiles through its own Field (whose last-tile memory is per reader), so the picture is the
        // same whatever the cores' order.
        let pix = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: w * h)
        let skyline = UnsafeMutableBufferPointer<Float>.allocate(capacity: w)
        let ridgeD = UnsafeMutableBufferPointer<Float>.allocate(capacity: w), ridgeH = UnsafeMutableBufferPointer<Float>.allocate(capacity: w)
        defer { pix.deallocate(); skyline.deallocate(); ridgeD.deallocate(); ridgeH.deallocate() }
        pix.initialize(repeating: 0); skyline.initialize(repeating: Float(h))
        ridgeD.initialize(repeating: 0); ridgeH.initialize(repeating: 0)
        let counts = UnsafeMutableBufferPointer<Int>.allocate(capacity: w)
        defer { counts.deallocate() }
        counts.initialize(repeating: 0)
        guard let bandSpans = await inBands(w, parallelism, { columns, stop -> [UInt32] in
            var ray = start
            let field = field.reader()
            var spans: [UInt32] = []
            spans.reserveCapacity(3 * 64 * columns.count)
            for x in columns {
                if stop.isSet { break }
                let u = (Double(x) + 0.5 - Double(w) / 2) / f
                let az = headingR + atan(u)
                let sa = sin(az), ca = cos(az)
                let fs = f * (1 + u * u).squareRoot()      // f / cos(daz)
                var yTopF = Double(h)
                var yTopI = h
                var below: UInt32 = 0                      // the colour of the last sample drawn (the next span's bottom)
                for i in 0..<samples[x] {
                    ray.step(sa, ca, sinD[i], cosD[i])
                    let zh = i >= ridgeFrom[x] ? zRidge[i] : zH[i]
                    let hgt = Double(field.height(zh, ray.xf, ray.yf))
                    let y = cy - fs * ((hgt - eye - curv[i]) / dist[i])
                    guard y < yTopF else { continue }
                    let top = y <= 0 ? 0 : Int(y.rounded(.up))
                    if top < yTopI {
                        let base = colour(field, ray.xf, ray.yf, zh, zI[i], cosLat)
                        let c = haze(base, hazeI[i], hazeColour)
                        paint(pix, w, x, top, yTopI, c, below)
                        spans.append(UInt32(top)); spans.append(base); spans.append(UInt32(i))
                        counts[x] += 1
                        below = c
                        yTopI = top
                    }
                    yTopF = y
                    ridgeD[x] = Float(dist[i]); ridgeH[x] = Float(hgt)
                    if yTopI <= 0 { break }
                }
                skyline[x] = Float(max(0, yTopF))
            }
            return spans
        }) else { return nil }
        var spanStart = [Int](repeating: 0, count: w + 1)
        for x in 0..<w { spanStart[x + 1] = spanStart[x] + counts[x] }
        return Panorama(view: view, argb: Array(pix), skylineY: Array(skyline), ridgeDistM: Array(ridgeD), ridgeHeightM: Array(ridgeH), eyeM: eye,
                        complete: fetched.complete && !preview, preview: preview,
                        spans: PanoramaSpans(data: Array(bandSpans.joined()), start: spanStart))
    }

    /// The panorama as a render with `air` would draw it: the same terrain, its haze redrawn for the new air (the air sets
    /// only the haze), without tracing or tiles: a few milliseconds. The pixels are exactly the full render's. Nil if `p` kept
    /// no spans.
    public static func retint(_ p: Panorama, air: SkyAir) -> Panorama? {
        guard let s = p.spans else { return nil }
        let w = p.view.width, h = p.view.height
        let hazeMax = air.hazeMax, hazeScaleM = air.hazeScaleM, hazeColour = air.hazeColour
        let hazeI = distances.map { Int(min(hazeMax, 1 - exp(-$0 / hazeScaleM)) * 256) }
        let pix = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: w * h)
        defer { pix.deallocate() }
        pix.initialize(repeating: 0)
        for x in 0..<w {
            var yTopI = h
            var below: UInt32 = 0
            for j in s.start[x]..<s.start[x + 1] {
                let top = Int(s.data[3 * j])
                let c = haze(s.data[3 * j + 1], hazeI[Int(s.data[3 * j + 2])], hazeColour)
                paint(pix, w, x, top, yTopI, c, below)
                below = c
                yTopI = top
            }
        }
        var view = p.view
        view.air = air
        return Panorama(view: view, argb: Array(pix), skylineY: p.skylineY, ridgeDistM: p.ridgeDistM, ridgeHeightM: p.ridgeHeightM,
                        eyeM: p.eyeM, complete: p.complete, preview: p.preview, spans: s)
    }

    /// Paints column x from `top` until `bottom` in c, blended down to `below` (0: none) so near ground isn't flat bands.
    static func paint(_ pix: UnsafeMutableBufferPointer<UInt32>, _ w: Int, _ x: Int, _ top: Int, _ bottom: Int, _ c: UInt32, _ below: UInt32) {
        let span = bottom - top
        if below == 0 || span < 3 {
            for r in top..<bottom { pix[r * w + x] = c }
        } else {
            for r in top..<bottom { pix[r * w + x] = lerp(c, below, ((r - top) * 256) / span) }
        }
    }

    /// Bands of columns per core in a render (see inBands).
    static let bandsPerCore = 4

    /// Set when the render's task is cancelled, for the Dispatch threads the columns run on (they don't see the task's).
    final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
        func set() { lock.lock(); stopped = true; lock.unlock() }
    }

    /// Runs `band` over the columns 0..<w, shared out in contiguous bands among `parallelism` cores (a few bands a core, so a
    /// core done early takes another; 1: one band, on this thread), and gives the bands' results in order; nil when the task
    /// is cancelled (a band stops at the next column once its Stop is set).
    static func inBands<T>(_ w: Int, _ parallelism: Int, _ band: @escaping (Range<Int>, Stop) -> T) async -> [T]? {
        let n = parallelism <= 1 ? 1 : min(w, parallelism * bandsPerCore)
        let stop = Stop()
        let results = BandResults<T>(n)
        await withTaskCancellationHandler {
            DispatchQueue.concurrentPerform(iterations: n) { b in results.put(b, band(w * b / n ..< w * (b + 1) / n, stop)) }
        } onCancel: { stop.set() }
        return Task.isCancelled ? nil : results.all
    }

    /// The bands' results, put in from the Dispatch threads.
    final class BandResults<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [T?]
        init(_ n: Int) { items = [T?](repeating: nil, count: n) }
        func put(_ i: Int, _ v: T) { lock.lock(); items[i] = v; lock.unlock() }
        var all: [T] { lock.lock(); defer { lock.unlock() }; return items.map { $0! } }
    }

    /// The index of the first sample at or beyond m metres.
    static func sampleAt(_ dist: [Double], _ m: Double) -> Int {
        var lo = 0, hi = dist.count
        while lo < hi { let mid = (lo + hi) / 2; if dist[mid] < m { lo = mid + 1 } else { hi = mid } }
        return lo
    }

    static func wrapped(_ z: Int, _ x: Int, _ y: Int) -> TileKey {
        let n = 1 << z
        return TileKey(z, x & (n - 1), max(0, min(n - 1, y)))
    }

    /// Satellite pixel (or a hillshaded earth tone where the imagery tile is missing), opaque, before the haze.
    static func colour(_ field: Field, _ xf: Double, _ yf: Double, _ zh: Int, _ zi: Int, _ cosLat: Double) -> UInt32 {
        let c = field.image(zi, xf, yf)
        // relief from the heights: light from the NW at 45 degrees, (east, north, up) = (-0.5, 0.5, 0.7071)
        let m = 256 << zh
        let ix = Int((xf * Double(m)).rounded(.down)), iy = Int((yf * Double(m)).rounded(.down))
        let mpp = TileMath.equatorM * cosLat / Double(m)
        let dzdx = Double(field.pixel(zh, ix + 1, iy) - field.pixel(zh, ix - 1, iy)) / (2 * mpp)
        let dzdn = Double(field.pixel(zh, ix, iy - 1) - field.pixel(zh, ix, iy + 1)) / (2 * mpp)
        let dot = max(0, min(1, (dzdx * 0.5 - dzdn * 0.5 + 0.7071) / (dzdx * dzdx + dzdn * dzdn + 1).squareRoot()))
        let r: Int, g: Int, b: Int
        if c != 0 {
            // the imagery has its own shadows; a mild extra shade keeps slopes readable once the night darkens it
            let k = 0.8 + 0.3 * dot
            r = min(255, Int(Double(c >> 16 & 0xFF) * k)); g = min(255, Int(Double(c >> 8 & 0xFF) * k)); b = min(255, Int(Double(c & 0xFF) * k))
        } else {
            let k = 0.35 + 0.75 * dot
            r = min(255, Int(Double(earth.r) * k)); g = min(255, Int(Double(earth.g) * k)); b = min(255, Int(Double(earth.b) * k))
        }
        return 0xFF00_0000 | UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b)
    }

    /// `base` with the haze mixed in, hazeI / 256 of hazeColour.
    static func haze(_ base: UInt32, _ hazeI: Int, _ hazeColour: UInt32) -> UInt32 {
        var r = Int(base >> 16 & 0xFF), g = Int(base >> 8 & 0xFF), b = Int(base & 0xFF)
        r += ((Int(hazeColour >> 16 & 0xFF) - r) * hazeI) >> 8
        g += ((Int(hazeColour >> 8 & 0xFF) - g) * hazeI) >> 8
        b += ((Int(hazeColour & 0xFF) - b) * hazeI) >> 8
        return 0xFF00_0000 | UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b)
    }

    /// a + (b - a) * f / 256 per channel, opaque.
    static func lerp(_ a: UInt32, _ b: UInt32, _ f: Int) -> UInt32 {
        func ch(_ s: UInt32) -> UInt32 {
            let x = Int(a >> s & 0xFF), y = Int(b >> s & 0xFF)
            return UInt32(x + ((y - x) * f >> 8)) << s
        }
        return 0xFF00_0000 | ch(16) | ch(8) | ch(0)
    }

    /// The server horizon's ridge distance by azimuth, from its DEM points: the farther of the two points around a
    /// direction (and of their alternates, the ridges other air would make the highest), with a margin for this renderer's
    /// own refraction. nil (march the whole way) where the points are more than a degree apart or there are none.
    struct Reach {
        let az: [Double], nearM: [Double], farM: [Double]
        static let maxGapDeg = 1.0

        init?(_ profile: [HorizonPoint]?) {
            let pts = (profile ?? []).filter { $0.isDem && $0.distanceKm != nil }
                .sorted { ($0.azimuthDeg).wrappedDegrees < ($1.azimuthDeg).wrappedDegrees }
            guard !pts.isEmpty else { return nil }
            az = pts.map { ($0.azimuthDeg).wrappedDegrees }
            nearM = pts.map { p in (p.alternates ?? []).reduce(p.distanceKm!) { $1.isEmpty ? $0 : min($0, $1[0]) } * 1000 }
            farM = pts.map { p in (p.alternates ?? []).reduce(p.distanceKm!) { $1.isEmpty ? $0 : max($0, $1[0]) } * 1000 }
        }

        func limitM(_ azDeg: Double) -> Double? { around(azDeg).map { min(maxD, max(farM[$0.0], farM[$0.1]) * 1.15 + 3000) } }
        func nearM(_ azDeg: Double) -> Double? { around(azDeg).map { min(nearM[$0.0], nearM[$0.1]) } }

        /// The indices of the points on either side of a direction (the same twice on an exact hit), or nil over a gap.
        func around(_ azDeg: Double) -> (Int, Int)? {
            let a = azDeg.wrappedDegrees
            var lo = 0, hi = az.count
            while lo < hi { let mid = (lo + hi) / 2; if az[mid] < a { lo = mid + 1 } else { hi = mid } }
            if hi < az.count && az[hi] == a { return (hi, hi) }
            let loI = hi - 1 < 0 ? az.count - 1 : hi - 1
            let hiI = hi >= az.count ? 0 : hi
            let gap = (az[hiI] - az[loI]).wrappedDegrees
            if az.count < 2 || gap > Self.maxGapDeg { return nil }
            return (loI, hiI)
        }
    }

    /// Walks a great circle from the observer, giving normalized Mercator coordinates (0...1) of each sample.
    struct Ray {
        let sinLat: Double, cosLat: Double, lon0: Double
        var xf = 0.0, yf = 0.0
        init(sinLat: Double, cosLat: Double, lon0: Double) { self.sinLat = sinLat; self.cosLat = cosLat; self.lon0 = lon0 }

        mutating func step(_ sinAz: Double, _ cosAz: Double, _ sinD: Double, _ cosD: Double) {
            let s = sinLat * cosD + cosLat * sinD * cosAz
            set(atan2(sinAz * sinD * cosLat, cosD - sinLat * s), s)
        }

        mutating func atObserver() { set(0, sinLat) }

        /// dLon east of the observer; s = the sine of the point's latitude.
        private mutating func set(_ dLon: Double, _ s: Double) {
            let x = (lon0 + dLon) / (2 * .pi) + 0.5
            xf = x - x.rounded(.down)
            let c = max(-0.9999, min(0.9999, s))
            yf = max(0, min(1, 0.5 - log((1 + c) / (1 - c)) / (4 * .pi)))
        }
    }

    /// Sampler over the tiles gathered for a render; a missing height tile reads as sea level.
    final class Field {
        let dem: [Int64: [UInt16]], img: [Int64: [UInt16]]
        private var lastKey: Int64 = -1
        private var lastTile: [UInt16]? = nil

        private init(dem: [Int64: [UInt16]], img: [Int64: [UInt16]]) { self.dem = dem; self.img = img }

        /// Another reader of the same tiles, for another thread (the last-tile memory above is not shared).
        func reader() -> Field { Field(dem: dem, img: img) }

        init(_ f: FetchedTiles) {
            func pack(_ d: [TileKey: [UInt16]]) -> [Int64: [UInt16]] {
                Dictionary(uniqueKeysWithValues: d.map { (Field.key($0.key.z, $0.key.x, $0.key.y), $0.value) })
            }
            dem = pack(f.heights)
            img = pack(f.imagery)
        }

        @inline(__always) static func key(_ z: Int, _ tx: Int, _ ty: Int) -> Int64 { Int64(z) << 48 | Int64(tx) << 24 | Int64(ty) }

        /// The height at global pixel (ix, iy) of zoom z.
        func pixel(_ z: Int, _ ix: Int, _ iy: Int) -> Float {
            let m = 256 << z
            let x = ix & (m - 1), y = max(0, min(m - 1, iy))
            let k = Self.key(z, x >> 8, y >> 8)
            if k != lastKey { lastKey = k; lastTile = dem[k] }
            guard let t = lastTile else { return 0 }
            return TileMath.unpackHeight(t[(y & 255) * 256 + (x & 255)])
        }

        func height(_ z: Int, _ xf: Double, _ yf: Double) -> Float {
            let m = Double(256 << z)
            let px = xf * m - 0.5, py = yf * m - 0.5
            let ix = Int(px.rounded(.down)), iy = Int(py.rounded(.down))
            let fx = Float(px - Double(ix)), fy = Float(py - Double(iy))
            let a = pixel(z, ix, iy), b = pixel(z, ix + 1, iy), c = pixel(z, ix, iy + 1), d = pixel(z, ix + 1, iy + 1)
            return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
        }

        private func imgPixel(_ z: Int, _ m: Int, _ ix0: Int, _ iy0: Int) -> UInt32 {
            let ix = ix0 & (m - 1), iy = max(0, min(m - 1, iy0))
            guard let t = img[Self.key(z, ix >> 8, iy >> 8)] else { return 0 }
            return TileMath.unpackColour(t[(iy & 255) * 256 + (ix & 255)])
        }

        /// The satellite colour, bilinear (so close ground isn't blocky), or 0 where that imagery tile is missing.
        func image(_ z: Int, _ xf: Double, _ yf: Double) -> UInt32 {
            if img.isEmpty { return 0 }
            let m = 256 << z
            let px = xf * Double(m) - 0.5, py = yf * Double(m) - 0.5
            let ix = Int(px.rounded(.down)), iy = Int(py.rounded(.down))
            let a = imgPixel(z, m, ix, iy)
            if a == 0 { return 0 }
            // a neighbour across a missing tile's edge: the pixel itself
            let b0 = imgPixel(z, m, ix + 1, iy), c0 = imgPixel(z, m, ix, iy + 1), d0 = imgPixel(z, m, ix + 1, iy + 1)
            let b = b0 != 0 ? b0 : a, c = c0 != 0 ? c0 : a, d = d0 != 0 ? d0 : a
            let fx = Int((px - Double(ix)) * 256), fy = Int((py - Double(iy)) * 256)
            func ch(_ s: UInt32) -> UInt32 {
                let top = Int(a >> s & 0xFF) * (256 - fx) + Int(b >> s & 0xFF) * fx
                let bot = Int(c >> s & 0xFF) * (256 - fx) + Int(d >> s & 0xFF) * fx
                return UInt32((top * (256 - fy) + bot * fy) >> 16) << s
            }
            return 0xFF00_0000 | ch(16) | ch(8) | ch(0)
        }
    }
}
