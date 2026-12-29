//
//  NetzView.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by Elyahu Jacobi on 2/20/25.
//
//  The sunrise countdown, as the Android app's NetzActivity: the place's own horizon toward the sunrise (terrain from the
//  refraction server or AWS, draped with Sentinel-2 imagery), under a sky as bright as the Sun's depression makes it,
//  with the time left in three big columns. After sunrise it counts up (dimmed) until chatzot, then down to the next
//  day's sunrise. The menu (or a tap on the ground) picks the first glimpse or the whole disk. Without terrain (the
//  switch off, or no tiles), the plain countdown under the sky. The calculations are ROYZmanimKit's (Netz/).
//

import SwiftUI
import UIKit
import KosherSwift
import ROYZmanimKit

/// A rendered panorama and its image (made off the main thread; never changed after).
struct NetzPicture: @unchecked Sendable {
    let panorama: Panorama
    let image: CGImage
    let vantage: HorizonSetPoint?
    let rise: (alt: Double, az: Double)
}

/// A rendered panorama and its image, as the render loop hands them over.
struct NetzRender: @unchecked Sendable {
    let panorama: Panorama
    let image: CGImage
}

/// A drawn sky: the grid stretched over the screen, and how lit and how coloured the ground is under it.
struct NetzSky: @unchecked Sendable {
    let image: CGImage
    let ground: Double
    let groundColour: Double
}

/// Set once, read from any thread.
final class NetzFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

@MainActor
final class NetzViewModel: ObservableObject {
    /// The second shown.
    @Published private(set) var now = Date()
    @Published var kind: SunriseKind {
        didSet {
            guard kind != oldValue else { return }
            defaults.set(kind.rawValue, forKey: SunriseKind.defaultsKey)
            reloadDays()
        }
    }
    /// Today's and tomorrow's sunrise of `kind`, once calculated (kept while newer data recalculates them).
    @Published private(set) var days: Days?
    @Published private(set) var picture: NetzPicture?
    /// The air at the counted sunrise, for the sky and the haze over the terrain (nil until first worked out).
    @Published private(set) var skyAir: SkyAir?
    @Published private(set) var sky: NetzSky?
    /// The sky before `sky`, which fades in over it from `skyChangedAt`.
    @Published private(set) var previousSky: NetzSky?
    @Published private(set) var skyChangedAt = Date.distantPast
    @Published private(set) var status: String?
    @Published private(set) var statusIsLoading = false

    struct DaysKey: Equatable {
        let kind: SunriseKind, date: String, place: String, context: ObjectIdentifier
    }
    struct Days {
        let key: DaysKey
        let today: NetzDay, tomorrow: NetzDay
    }

    let defaults = UserDefaults.getMyUserDefaults()
    private var geoLocation: GeoLocation { GlobalStruct.geoLocation }
    private var context: ROYZmanimContext?
    private var clock: Task<Void, Never>?
    private var daysTask: Task<Void, Never>?
    private var computingKey: DaysKey?
    private var renderTask: Task<Void, Never>?
    private var skyAirTask: Task<Void, Never>?
    private var skyAirKey: String?
    private var skyTask: Task<Void, Never>?
    private var skyKey: String?
    /// The air the sky's tables are built for (see `updateSkyTablesAir`); nil until the first air, so no sky meanwhile.
    private var skyTablesAir: SkyAir?
    private var openedAt = Date()
    private var skyEveryS = NetzViewModel.skyEveryS
    private var pictureKey: String?
    /// The picture for typical air, and the view it was last asked for.
    private var terrain: NetzPicture?
    private var terrainView: PanoramaView?
    private var hazeTask: Task<Void, Never>?
    private var pixelSize = CGSize.zero
    private var observers: [NSObjectProtocol] = []
    private var idleTimerWasDisabled = false
    private var statusDismissed = false
    private var failureShown: Double?
    private var failureUntil: Date?

    static let offlineRetryNs: UInt64 = 60_000_000_000
    /// How many times a picture drawn partly from AWS heights is redrawn, a minute apart.
    static let maxRedraws = 3
    /// How long the picture may take before a rough preview is drawn meanwhile.
    static let previewAfterNs: UInt64 = 1_500_000_000
    /// How often the sky is worked out again (s); slower on a phone where it takes more than a tenth of that.
    static let skyEveryS = 5.0
    static let skyDuty = 10.0
    static let skyMaxEveryS = 60.0
    /// A new sky fades in over this long (s).
    static let skyFadeS = 1.2
    /// Setting up a sky longer than this (s) was building its air's tables.
    static let skyTablesS = 0.15
    /// How long the sky waits for the day's air before it is drawn for typical air.
    static let firstAirWaitS = 3.0

    init() {
        kind = SunriseKind(stored: UserDefaults.getMyUserDefaults().string(forKey: SunriseKind.defaultsKey))
    }

    // MARK: Life cycle

    func start() {
        openedAt = Date()
        idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        statusDismissed = false
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: ROYZmanim.statusDidChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.reloadDays(); self?.refreshStatus() }
            },
            center.addObserver(forName: ROYZmanim.dataSettingsDidChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.loadData() }
            },
            center.addObserver(forName: ROYZmanim.refreshDue, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.loadData() } // a newer forecast is due while the countdown is open
            },
        ]
        clock = Task { [weak self] in
            while !Task.isCancelled {
                guard let self = self else { return }
                self.tick()
                let ms = UInt64((Date().timeIntervalSince1970 * 1000).rounded()) % 1000
                try? await Task.sleep(nanoseconds: (1000 - ms) * 1_000_000)
            }
        }
        loadData()
    }

    func stop() {
        UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        for task in [clock, daysTask, renderTask, hazeTask, skyAirTask, skyTask] { task?.cancel() }
        clock = nil; daysTask = nil; renderTask = nil; hazeTask = nil; skyAirTask = nil; skyTask = nil
        computingKey = nil; pictureKey = nil; skyAirKey = nil; skyKey = nil; skyTablesAir = nil
        terrainView = terrain.flatMap { $0.panorama.complete ? $0.panorama.view : nil } // drawn again when opened again only if it isn't done
    }

    /// The place's data: the stored data while current, else downloaded (the zmanim screen usually has it already).
    func loadData() {
        reloadDays()
        let geoLocation = self.geoLocation, defaults = self.defaults
        Task { [weak self] in
            await ROYZmanim.load(geoLocation: geoLocation, defaults: defaults, quick: true)
            self?.reloadDays()
            self?.refreshStatus()
        }
    }

    func setPixelSize(_ size: CGSize) {
        guard size != pixelSize else { return }
        pixelSize = size
        updatePicture()
    }

    func dismissStatus() {
        statusDismissed = true
        status = nil
    }

    private func tick() {
        now = Date()
        if let d = days, d.key.date != Self.dateKey(now, geoLocation) { reloadDays() }
        if failureUntil.map({ now >= $0 }) ?? false { failureUntil = nil; refreshStatus() }
        updatePicture()
        updateSky()
    }

    // MARK: The days

    /// The days on show: of the chosen kind and today's date (newer data for them leave the old times up meanwhile).
    var shownDays: Days? {
        guard let d = days, d.key.kind == kind, d.key.date == Self.dateKey(now, geoLocation) else { return nil }
        return d
    }

    var phase: NetzPhase? {
        shownDays.map {
            let geo = geoLocation
            return NetzCountdown.phase(today: $0.today, tomorrow: $0.tomorrow, now: now,
                                       beforeNoon: NetzScene.sun(at: now, lat: geo.getLatitude(), lon: geo.getLongitude()).az < 180)
        }
    }

    static func dateKey(_ date: Date, _ geo: GeoLocation) -> String {
        LocalDate(date: date, timeZone: geo.getTimeZone()).description
    }

    /// Recalculates the days when the kind, the date, the place or the data changed (off the main thread: with new data
    /// each sunrise is traced through the air).
    func reloadDays() {
        let geo = geoLocation
        let calendar = ROYZmanim.calendar(geoLocation: geo, defaults: defaults)
        let context = calendar.context
        self.context = context
        let today = LocalDate(date: Date(), timeZone: geo.getTimeZone())
        let key = DaysKey(kind: kind, date: today.description, place: "\(geo.getLatitude()),\(geo.getLongitude())",
                          context: ObjectIdentifier(context))
        guard days?.key != key, computingKey != key else { return }
        computingKey = key
        // the haze's make-up for the sky, fetched while the sunrises are worked out
        if context.haze != nil {
            SkyAirClient.prefetch(ROYZmanim.provider.loader.env, lat: geo.getLatitude(), lon: geo.getLongitude())
        }
        daysTask?.cancel()
        let kind = self.kind
        let quick = days.map { $0.key.kind != kind || $0.key.date != key.date } ?? true
        daysTask = Task { [weak self] in
            // nothing up yet for this kind and date: the sunrises first, so the countdown starts at once; the one it counts to
            // first (today's before noon, else tomorrow's), the other after it
            if quick {
                let beforeNoon = NetzScene.sun(at: Date(), lat: geo.getLatitude(), lon: geo.getLongitude()).az < 180
                let pending = NetzDay(sunrise: nil, fromTerrain: false, chatzot: nil, hatzotHalayla: nil, partial: true)
                let firstDate = beforeNoon ? today : today.plusDays(1)
                let first = await Task.detached(priority: .userInitiated) {
                    NetzCountdown.day(geoLocation: geo, context: context, date: firstDate, kind: kind, full: false)
                }.value
                guard let self = self, !Task.isCancelled, self.computingKey == key else { return }
                self.days = beforeNoon ? Days(key: key, today: first, tomorrow: pending) : Days(key: key, today: pending, tomorrow: first)
                self.updatePicture()
                let second = await Task.detached(priority: .userInitiated) {
                    NetzCountdown.day(geoLocation: geo, context: context, date: beforeNoon ? today.plusDays(1) : today, kind: kind, full: false)
                }.value
                guard !Task.isCancelled, self.computingKey == key else { return }
                self.days = beforeNoon ? Days(key: key, today: first, tomorrow: second) : Days(key: key, today: second, tomorrow: first)
                self.updatePicture()
            }
            let pair = await Task.detached(priority: .userInitiated) {
                (NetzCountdown.day(geoLocation: geo, context: context, date: today, kind: kind),
                 NetzCountdown.day(geoLocation: geo, context: context, date: today.plusDays(1), kind: kind))
            }.value
            guard let self = self, !Task.isCancelled, self.computingKey == key else { return }
            self.computingKey = nil
            self.days = Days(key: key, today: pair.0, tomorrow: pair.1)
            self.refreshStatus()
            self.updatePicture()
        }
        refreshStatus()
    }

    // MARK: Status

    /// Downloading or calculating (the counted sunrise may still move), or the last update failing, for a few seconds.
    func refreshStatus() {
        if statusDismissed { status = nil; return }
        if let text = ROYZmanim.statusText(geoLocation: geoLocation, defaults: defaults) {
            status = text; statusIsLoading = true
        } else if computingKey != nil && days != nil {
            status = ROYZmanim.calculatingSunriseText; statusIsLoading = true
        } else if let failed = ROYZmanim.lastFailure(geoLocation: geoLocation), failed != failureShown,
                  Date().timeIntervalSince1970 * 1000 - failed < 60_000 {
            failureShown = failed
            failureUntil = Date().addingTimeInterval(4)
            status = ROYZmanim.updateFailedText; statusIsLoading = false
        } else if failureUntil == nil {
            status = nil; statusIsLoading = false
        }
    }

    // MARK: The picture

    /// The panorama toward the counted sunrise, from the vantage point that sees it. Drawn again only when the counted
    /// sunrise, the data or the screen changes. It doesn't depend on the elevation setting, as the visible sunrise doesn't.
    /// It is drawn for typical air rather than waiting for the day's, which only changes the haze (see `showTerrain`). The last
    /// picture, if any, stays up until the next is ready.
    private func updatePicture() {
        guard let context = context, let target = phase?.day.sunrise else { return }
        updateSkyAir(context: context, target: target)
        guard pixelSize.width >= 1, pixelSize.height >= 1 else { return }
        let key = "\(target.timeIntervalSince1970)|\(Int(pixelSize.width))x\(Int(pixelSize.height))|\(ObjectIdentifier(context).hashValue)"
        guard key != pictureKey else { return }
        pictureKey = key
        let geo = geoLocation
        let set = context.horizon
        let rise = NetzScene.sun(at: target, lat: geo.getLatitude(), lon: geo.getLongitude())
        let vantage = NetzScene.vantage(set, sunriseAzDeg: rise.az)
        let view = NetzScene.view(lat: geo.getLatitude(), lon: geo.getLongitude(), set: set, vantage: vantage, rise: rise,
                                  screenWidth: Int(pixelSize.width), screenHeight: Int(pixelSize.height))
        guard view != terrainView else { showTerrain(); return } // drawn, or being drawn; its haze may not be (closed meanwhile)
        terrainView = view
        render(view, vantage: vantage, rise: rise)
    }

    /// Shows the terrain with the day's haze, or typical haze until the day's air is known: a few milliseconds.
    private func showTerrain() {
        guard let terrain = terrain else { return }
        hazeTask?.cancel()
        guard let air = skyAir, air != terrain.panorama.view.air else { picture = terrain; return }
        hazeTask = Task { @MainActor [weak self] in
            let done = await Task.detached(priority: .medium) { () -> NetzRender? in
                guard let p = PanoramaRenderer.retint(terrain.panorama, air: air), let image = NetzViewModel.image(p) else { return nil }
                return NetzRender(panorama: p, image: image)
            }.value
            guard let self = self, !Task.isCancelled else { return }
            self.picture = done.map { NetzPicture(panorama: $0.panorama, image: $0.image, vantage: terrain.vantage, rise: terrain.rise) } ?? terrain
        }
    }

    /// The air at the counted sunrise: worked out again for another date, place or data (the last one stays meanwhile).
    private func updateSkyAir(context: ROYZmanimContext, target: Date) {
        let geo = geoLocation
        let date = LocalDate(date: target, timeZone: geo.getTimeZone())
        let key = "\(date.description)|\(geo.getLatitude()),\(geo.getLongitude())|\(ObjectIdentifier(context).hashValue)"
        guard key != skyAirKey else { return }
        skyAirKey = key
        skyAirTask?.cancel()
        let environment = ROYZmanim.provider.loader.env
        skyAirTask = Task { [weak self] in
            let air = await Task.detached(priority: .utility) {
                await NetzScene.skyAir(context: context, lat: geo.getLatitude(), lon: geo.getLongitude(), date: date, event: .sunrise,
                                       at: target, environment: environment)
            }.value
            guard let self = self, !Task.isCancelled, self.skyAirKey == key else { return }
            if air != self.skyAir { self.skyAir = air; self.showTerrain() }
        }
    }

    /// The sky's tables for an air take seconds to build, so while the place's data are still downloading a new air waits (the
    /// sky drawn for the last one stays up) until the download is done, and the tables are built once, for the air it brings.
    /// The first air is used as soon as it is worked out (typical air if that takes more than `firstAirWaitS`, as offline), not
    /// typical air first and then the day's. The picture follows every air: redrawing its haze takes milliseconds.
    private func updateSkyTablesAir() {
        if let air = skyAir {
            if skyTablesAir == nil || !ROYZmanim.provider.status(for: geoLocation).isDownloading { skyTablesAir = air }
        } else if skyTablesAir == nil, Date().timeIntervalSince(openedAt) >= Self.firstAirWaitS {
            skyTablesAir = .typical
        }
    }

    /// The sky in every direction on the screen, for the Sun at the sky's time, the day's air, the light pollution and the
    /// eye's height, seen as the picture sees it: worked out off the main thread every `skyEveryS` (the last sky stays up
    /// until the next is ready), one at a time.
    private func updateSky() {
        updateSkyTablesAir()
        guard pixelSize.width >= 1, pixelSize.height >= 1, skyTask == nil, let air = skyTablesAir else { return }
        let geo = geoLocation
        let skyTime = NetzCountdown.skyTime(phase, now: now)
        let second = (skyTime.timeIntervalSince1970 / skyEveryS).rounded(.down) * skyEveryS
        let w = Int(pixelSize.width), h = Int(pixelSize.height)
        let view = picture?.panorama.view
        let riseAz = phase?.day.sunrise.map { NetzScene.sun(at: $0, lat: geo.getLatitude(), lon: geo.getLongitude()).az }
        let heading = view?.headingDeg ?? riseAz ?? NetzScene.sun(at: now, lat: geo.getLatitude(), lon: geo.getLongitude()).az
        let centreAlt = view?.centreAltDeg ?? 0
        let renderW = min(w, NetzScene.maxRenderWidth), renderH = max(1, h * renderW / max(1, w))
        let fov = max(NetzScene.minFovDeg, min(NetzScene.maxFovDeg, NetzScene.baseFovDeg * Double(renderW) / Double(renderH)))
        let elevation = picture?.vantage?.height ?? 0
        let lightPollution = context?.haze?.blpCdM2
        let key = "\(second)|\(w)x\(h)|\(heading)|\(centreAlt)|\(air.hashValue)|\(elevation)|\(lightPollution ?? -1)"
        guard key != skyKey else { return }
        skyTask = Task { [weak self] in
            let image = await Task.detached(priority: .medium) { () -> (NetzSky?, Double) in
                let t0 = Date()
                let im = NetzScene.sky(at: Date(timeIntervalSince1970: second), lat: geo.getLatitude(), lon: geo.getLongitude(),
                                       timeZone: geo.getTimeZone(), air: air, elevationM: elevation, lightPollutionBlp: lightPollution,
                                       widthPx: w, heightPx: h, headingDeg: heading, centreAltDeg: centreAlt,
                                       horizonFraction: NetzScene.horizonFraction, fovDeg: fov)
                return (NetzViewModel.image(im).map { NetzSky(image: $0, ground: im.ground, groundColour: im.groundColour) },
                        Date().timeIntervalSince(t0))
            }.value
            guard let self = self else { return }
            self.skyTask = nil
            guard !Task.isCancelled, let sky = image.0 else { return }
            self.skyKey = key
            self.previousSky = self.sky
            self.sky = sky
            self.skyChangedAt = Date()
            // a frame building new tables is a one-off: it does not set the pace
            if image.1 <= NetzViewModel.skyTablesS {
                self.skyEveryS = min(NetzViewModel.skyMaxEveryS, max(NetzViewModel.skyEveryS, (image.1 * NetzViewModel.skyDuty).rounded(.up)))
            }
        }
    }

    /// Draws the picture, below the visible sunrise's priority but not at the background's, with which the screen stayed empty until
    /// the sunrise was worked out: a rough preview when the real one takes more than 1.5 s, the real one, then (drawn partly from AWS
    /// heights while the server was slow) up to three redraws a minute apart; offline with nothing cached, a try a minute.
    private func render(_ view: PanoramaView, vantage: HorizonSetPoint?, rise: (alt: Double, az: Double)) {
        renderTask?.cancel()
        renderTask = Self.render(view) { [weak self] p, image in
            self?.terrain = NetzPicture(panorama: p, image: image, vantage: vantage, rise: rise)
            self?.showTerrain()
        }
    }

    /// The render loop of `render(_:vantage:rise:)`, shown with `show` (the horizon view draws its pictures with it too).
    static func render(_ view: PanoramaView, show: @escaping @MainActor (Panorama, CGImage) -> Void) -> Task<Void, Never> {
        let cache = ROYZmanim.cacheDirectory
        let shown = NetzFlag()
        return Task { @MainActor in
            func draw(_ preview: Bool) -> Task<NetzRender?, Never> {
                Task.detached(priority: preview ? .userInitiated : .medium) {
                    // a fresh fetcher per attempt: it gives up on a host for its lifetime once it looks unreachable
                    let tiles = TerrainTiles(cacheDirectory: cache, terrainKey: view.terrainKey)
                    guard let p = await PanoramaRenderer.render(tiles, view, preview: preview),
                          let image = NetzViewModel.image(p) else { return nil }
                    return NetzRender(panorama: p, image: image)
                }
            }
            func await_(_ t: Task<NetzRender?, Never>) async -> NetzRender? {
                await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
            }
            var first = true, redraws = 0
            while !Task.isCancelled {
                let full = draw(false)
                if first {
                    first = false
                    // the real picture as soon as it's done; a rough one meanwhile if that takes a while
                    let watcher = Task { @MainActor in
                        if let p = await full.value, !Task.isCancelled { shown.set(); show(p.panorama, p.image) }
                    }
                    try? await Task.sleep(nanoseconds: NetzViewModel.previewAfterNs)
                    if !shown.isSet, !Task.isCancelled, let rough = await await_(draw(true)), !shown.isSet, !Task.isCancelled {
                        show(rough.panorama, rough.image)
                    }
                    _ = await withTaskCancellationHandler { await watcher.value } onCancel: { watcher.cancel(); full.cancel() }
                }
                let p = await await_(full)
                if Task.isCancelled { return }
                if let p = p {
                    show(p.panorama, p.image)
                    if p.panorama.complete { return }
                    redraws += 1
                    if redraws > NetzViewModel.maxRedraws { return }
                }
                try? await Task.sleep(nanoseconds: NetzViewModel.offlineRetryNs)
            }
        }
    }

    /// The panorama's pixels as an image.
    nonisolated static func image(_ p: Panorama) -> CGImage? {
        image(p.argb, width: p.view.width, height: p.view.height)
    }

    /// The sky's grid as an image.
    nonisolated static func image(_ s: SkyImage) -> CGImage? {
        image(s.argb, width: s.cols, height: s.rows)
    }

    /// Pixels as an image (0xAARRGGBB words: premultiplied-first, little-endian).
    nonisolated static func image(_ argb: [UInt32], width w: Int, height h: Int) -> CGImage? {
        let data = argb.withUnsafeBytes { Data($0) } as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

struct NetzView: View {
    @StateObject private var viewModel = NetzViewModel()
    @Environment(\.dismiss) private var dismiss
    @State private var showKindPicker = false

    static let imageryCredit = "Sentinel-2 cloudless – https://s2maps.eu by EOX IT Services GmbH (Contains modified Copernicus Sentinel data 2016)\nTerrain: ROYZmanim server (SRTM, FABDEM, national surveys); elsewhere AWS Terrain Tiles (Mapzen)"

    var body: some View {
        GeometryReader { geometry in
            // the picture fills the screen; the text and buttons keep to the safe area
            let insets = geometry.safeAreaInsets
            let full = CGSize(width: geometry.size.width + insets.leading + insets.trailing,
                              height: geometry.size.height + insets.top + insets.bottom)
            let scene = NetzSceneLayout(picture: viewModel.picture, phase: viewModel.phase, now: viewModel.now, kind: viewModel.kind,
                                        sky: viewModel.sky, previousSky: viewModel.previousSky, skyFade: 1, size: full)
            // the countdown fills the sky above the horizon (at least the top 35% of the screen), under the buttons
            let horizon = min(max(scene.horizonY, full.height * 0.35), full.height) - insets.top
            let countdownTop: CGFloat = 56
            ZStack(alignment: .top) {
                if let phase = viewModel.phase {
                    NetzCountdownText(phase: phase, now: viewModel.now, kind: viewModel.kind,
                                      width: geometry.size.width, height: max(80, horizon - countdownTop))
                        .padding(.top, countdownTop)
                } else {
                    VStack(spacing: 14) {
                        ProgressView().progressViewStyle(CircularProgressViewStyle(tint: .white)).scaleEffect(1.4)
                        Text("Calculating sunrise…").font(.title3).foregroundColor(.white)
                    }
                    .padding(.top, max(countdownTop, horizon * 0.4))
                    .accessibilityElement(children: .combine)
                }

                bottomBar
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 8)

                topBar.padding(.top, 4)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .background(
                // each new sky fades in over the one before (the first over the night sky)
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: viewModel.now.timeIntervalSince(viewModel.skyChangedAt) > NetzViewModel.skyFadeS + 1)) { timeline in
                    Canvas { context, canvasSize in
                        var faded = scene
                        faded.skyFade = min(1, max(0, timeline.date.timeIntervalSince(viewModel.skyChangedAt) / NetzViewModel.skyFadeS))
                        faded.draw(in: &context, size: canvasSize)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel(viewModel.picture != nil ? Text("The horizon toward sunrise, with the Sun") : Text("The sky toward sunrise"))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onEnded { drag in
                    // a tap on the ground picks the sunrise counted to
                    guard abs(drag.translation.width) < 10, abs(drag.translation.height) < 10 else { return }
                    if drag.location.y >= scene.groundTop(atX: drag.location.x) { showKindPicker = true }
                })
                .ignoresSafeArea()
            )
            .onAppear { viewModel.setPixelSize(Self.pixels(full)) }
            .onChange(of: full) { viewModel.setPixelSize(Self.pixels($0)) }
        }
        .background(Color.black.ignoresSafeArea())
        .navigationBarHidden(true)
        .statusBarHidden(true)
        .onAppear { viewModel.start() }
        .onDisappear { viewModel.stop() }
        .confirmationDialog(Text("Count down to"), isPresented: $showKindPicker, titleVisibility: .visible) {
            ForEach(SunriseKind.allCases, id: \.self) { k in
                Button(k.title) { viewModel.kind = k }
            }
        }
    }

    private static func pixels(_ size: CGSize) -> CGSize {
        let scale = UIScreen.main.scale
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    /// Back, and the menu of the sunrise counted to, in round buttons over the sky.
    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.backward")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel(Text("Back"))
            Spacer()
            Menu {
                Picker("Count down to", selection: $viewModel.kind) {
                    ForEach(SunriseKind.allCases, id: \.self) { k in
                        Text(k.title).tag(k)
                    }
                }
            } label: {
                Image(systemName: viewModel.kind == .fullReveal ? "sun.max" : "sunrise")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel(Text("Count down to"))
            .accessibilityValue(Text(viewModel.kind.title))
        }
        .foregroundColor(.white)
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 16)
    }

    /// The data's status (tap to dismiss), and the imagery's credit under the picture.
    private var bottomBar: some View {
        VStack(spacing: 10) {
            if let status = viewModel.status {
                Button { viewModel.dismissStatus() } label: {
                    HStack(spacing: 10) {
                        if viewModel.statusIsLoading {
                            ProgressView().progressViewStyle(CircularProgressViewStyle(tint: .white))
                        }
                        Text(status).font(.footnote)
                        Image(systemName: "xmark").font(.caption2).opacity(0.7).accessibilityHidden(true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                }
                .foregroundColor(.white)
                .environment(\.colorScheme, .dark)
                .accessibilityHint(Text("Dismiss"))
            }
            if viewModel.picture != nil {
                Text(verbatim: Self.imageryCredit)
                    .font(.system(size: 9))
                    .foregroundColor(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// The picture's geometry on the screen and its drawing: the sky, the Sun behind the terrain, the terrain (darkened by
/// the night) and where the counted sunrise comes up over the ridge.
struct NetzSceneLayout {
    let picture: NetzPicture?
    let phase: NetzPhase?
    let now: Date
    let kind: SunriseKind
    let sky: NetzSky?
    let previousSky: NetzSky?
    /// How far the sky has faded in over the one before (0...1).
    var skyFade: Double
    let size: CGSize
    /// The sky until it is first worked out.
    static let nightSky = Color(.sRGB, red: 0x04 / 255.0, green: 0x06 / 255.0, blue: 0x0c / 255.0, opacity: 1)
    /// Points per rendered pixel.
    private var scale: CGFloat { picture.map { size.width / CGFloat($0.panorama.view.width) } ?? 1 }

    /// The y (points) of altitude 0 toward the counted sunrise.
    var horizonY: CGFloat {
        guard let p = picture?.panorama, let c = p.view.project(azDeg: p.view.headingDeg, altDeg: 0) else {
            return size.height * CGFloat(NetzScene.horizonFraction)
        }
        return CGFloat(c.y) * scale
    }

    func groundTop(atX x: CGFloat) -> CGFloat {
        guard let p = picture?.panorama else { return size.height * CGFloat(NetzScene.horizonFraction) }
        return CGFloat(p.skyline(atX: Double(x / scale))) * scale
    }

    func draw(in context: inout GraphicsContext, size: CGSize) {
        let rect = CGRect(origin: .zero, size: size)
        // the sky (see PhysicalSky), its small grid stretched smoothly over the screen
        let fade = sky == nil ? 0 : skyFade
        if fade < 1 {
            if let under = previousSky {
                context.draw(Image(decorative: under.image, scale: 1).interpolation(.high), in: rect)
            } else {
                context.fill(Path(rect), with: .color(Self.nightSky))
            }
        }
        if let sky = sky {
            context.drawLayer { layer in
                layer.opacity = fade
                layer.draw(Image(decorative: sky.image, scale: 1).interpolation(.high), in: rect)
            }
        }
        guard let picture = picture else { return }
        let pano = picture.panorama

        // the Sun now, behind the terrain (drawn first, so the ridge hides what is below it), raised or lowered by the
        // sun offset so it clears the drawn ridge when the countdown ends
        let offset = NetzScene.sunOffset(in: pano, rise: picture.rise, kind: kind, fromTerrain: phase?.day.fromTerrain ?? false)
        let lat = GlobalStruct.geoLocation.getLatitude(), lon = GlobalStruct.geoLocation.getLongitude()
        if let disc = NetzScene.sunDisc(at: now, in: pano, lat: lat, lon: lon, offsetDeg: offset) {
            let c = CGPoint(x: CGFloat(disc.x) * scale, y: CGFloat(disc.y) * scale)
            let r = CGFloat(disc.radius) * scale
            let glow = Gradient(colors: [Color(red: 1, green: 0xc8 / 255.0, blue: 0x61 / 255.0, opacity: 0x99 / 255.0),
                                         Color(red: 1, green: 0xc8 / 255.0, blue: 0x61 / 255.0, opacity: 0)])
            context.fill(Path(ellipseIn: CGRect(x: c.x - r * 4, y: c.y - r * 4, width: r * 8, height: r * 8)),
                         with: .radialGradient(glow, center: c, startRadius: 0, endRadius: r * 4))
            context.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                         with: .color(Color(red: 1, green: 0xe6 / 255.0, blue: 0xa3 / 255.0)))
        }

        // the terrain as lit now: dimmer, and greyer in night vision
        let from = previousSky ?? sky
        let ground = from.map { $0.ground + ((sky?.ground ?? $0.ground) - $0.ground) * fade } ?? PhysicalSky.minGround
        let groundColour = from.map { $0.groundColour + ((sky?.groundColour ?? $0.groundColour) - $0.groundColour) * fade } ?? 0
        context.drawLayer { layer in
            layer.addFilter(.saturation(groundColour))
            layer.addFilter(.colorMultiply(Color(white: ground)))
            layer.draw(Image(decorative: picture.image, scale: 1).interpolation(.medium), in: rect)
        }

        // the horizon the Sun comes up over: a gold line along the drawn ridge, with a thin dark edge for the sky and the ground
        let ridge = ridgeLine(pano, width: size.width)
        context.stroke(ridge, with: .color(Color(red: 0.49, green: 0.18, blue: 0.07, opacity: 0.8)),
                       style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
        context.stroke(ridge, with: .color(Color(red: 0.96, green: 0.71, blue: 0)),
                       style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
    }

    /// The top of the terrain across the screen; where no terrain was hit, the level horizon.
    private func ridgeLine(_ pano: Panorama, width: CGFloat) -> Path {
        let noTerrain = Double(pano.view.height) - 0.5
        let level = horizonY
        var path = Path()
        var x: CGFloat = 0
        while x <= width {
            let top = pano.skyline(atX: Double(x / scale))
            let y = top >= noTerrain ? level : CGFloat(top) * scale
            if x == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            x += 2
        }
        return path
    }
}

/// The label, the kind of sunrise, and the time in three columns, in the sky above the horizon.
struct NetzCountdownText: View {
    let phase: NetzPhase
    let now: Date
    let kind: SunriseKind
    let width: CGFloat
    let height: CGFloat

    private var names: ZmanimTimeNames { ZmanimTimeNames(defaults: UserDefaults.getMyUserDefaults()) }
    private var label: LocalizedStringKey { phase.countingUp ? "Since Sunrise:" : "Sunrise Countdown:" }

    var body: some View {
        let clock = NetzCountdown.clock(phase, now: now)
        let labelSize = min(max(min(width, height * 1.6) * 0.065, 20), 44)
        // two digits plus a small unit in a third of the width, and not taller than the space under the label
        let digitSize = min(width / 3 / 1.9, height * 0.42)
        // after sunrise the numbers dim: it has passed
        let textOpacity = phase.countingUp ? 0.55 : 1.0
        let parts = clock.map { [$0.hours, $0.minutes, $0.seconds].map { String(format: "%02d", $0) } } ?? ["--", "--", "--"]
        let units: [LocalizedStringKey] = ["hr", "min", "sec"]

        VStack(spacing: 4) {
            Text(label)
                .font(.system(size: labelSize, weight: .bold))
            Group {
                if phase.day.fromTerrain {
                    Text(kind.title)
                } else {
                    Text(kind.title) + Text(verbatim: " (\(names.getMishorString()))")
                }
            }
            .font(.system(size: labelSize * 0.45))
            .opacity(0.8)
            HStack(alignment: .lastTextBaseline, spacing: 0) {
                ForEach(0..<3, id: \.self) { i in
                    HStack(alignment: .lastTextBaseline, spacing: 2) {
                        Text(verbatim: parts[i])
                            .font(.system(size: digitSize, weight: .bold, design: .rounded).monospacedDigit())
                        Text(units[i])
                            .font(.system(size: digitSize * 0.3, weight: .bold))
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity)
                }
            }
            .opacity(textOpacity)
            .frame(maxHeight: .infinity)
        }
        .foregroundColor(.white)
        .multilineTextAlignment(.center)
        .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 2)
        .frame(width: width, height: height, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label) + Text(verbatim: " ") + Text(kind.title))
        .accessibilityValue(Text(verbatim: clock.flatMap { Self.spoken.string(from: TimeInterval($0.totalSeconds)) } ?? ""))
        .accessibilityAddTraits(.updatesFrequently)
    }

    private static let spoken: DateComponentsFormatter = {
        let f = DateComponentsFormatter()
        f.allowedUnits = [.hour, .minute, .second]
        f.unitsStyle = .full
        f.zeroFormattingBehavior = .dropLeading
        return f
    }()
}

extension SunriseKind {
    /// The name in the menu and under the countdown's label (Android netz_any_peak / netz_full_reveal).
    var title: LocalizedStringKey {
        switch self {
        case .anyPeak: return "Any-Peak Sunrise (ROY, YY)"
        case .fullReveal: return "Full Solar-Reveal Sunrise (HB)"
        }
    }
}

#Preview {
    NetzView()
}
