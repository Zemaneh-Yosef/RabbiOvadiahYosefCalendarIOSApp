//
//  HorizonView.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  The horizon view, for checking the visible sunrise (and sunset) of a date, as the Android app's HorizonViewActivity
//  (commit efee2b7; the phone adaptation of the website's /horizon-3d page): the place's terrain toward it, drawn as on the
//  Netz screen, the sky and the Sun at a chosen moment of the day, and what the calendar says about it. Opened from the
//  location dialog. The Sun is placed in the air the calendar computes the visible sunrise with (getRefractionFor), so at
//  the calendar's time its top (Any Peak) or bottom (Full Reveal) meets the ridge. Where the refraction server has a
//  horizon the ridge is the Netz screen's gold line; elsewhere only the drawn terrain, dashed. The calculations are
//  ROYZmanimKit's (Netz/HorizonScene).
//

import SwiftUI
import UIKit
import KosherSwift
import ROYZmanimKit

/// A date's moments. netz: the visible sunrise of the kind chosen (netzVisible) or the sea-level fallback; shkia: the
/// listed sunset; rangeFrom / rangeTo: the time slider's ends, the Sun 19.8 degrees below the horizon morning and evening.
struct HorizonMoments {
    let alot: Date?, netz: Date?, netzVisible: Bool, seaRise: Date?, chatzot: Date?
    let plag: Date?, shkia: Date?, seaSet: Date?, tzet: Date?
    let rangeFrom: Date?, rangeTo: Date?
}

/// The view as it is now (it moves at once) and the view the terrain is drawn for (once it keeps still).
struct HorizonLook: Equatable {
    var heading: Double, fov: Double, centreAlt: Double
}

/// What the sky is drawn for: a moment (to every 5 s), the picture's size and view, and the air.
struct HorizonSkyRequest: Hashable {
    let second: Double, wPx: Int, hPx: Int, heading: Double, centreAlt: Double, fov: Double
    let air: SkyAir, lightPollution: Double?, elevation: Double
}

@MainActor
final class HorizonViewModel: ObservableObject {
    /// This screen's own choice of sunrise (the Netz screen's is left alone).
    static let kindKey = "horizonViewSunriseKind"

    @Published var date: LocalDate {
        didSet { if date != oldValue { update() } }
    }
    /// The moment shown; nil until the day's sunrise is known (another day than today opens at it).
    @Published var time: Date? {
        didSet { if time != oldValue { update() } }
    }
    /// The event faced (nil: by where the Sun is at the moment shown).
    @Published var event: SolarEvent? {
        didSet { if event != oldValue { update() } }
    }
    @Published var follow = false {
        didSet { if follow != oldValue { update() } }
    }
    @Published var kind: SunriseKind {
        didSet {
            guard kind != oldValue else { return }
            defaults.set(kind.rawValue, forKey: Self.kindKey)
            update()
        }
    }
    /// Looking around: a direction chosen by dragging (nil: the event's Sun, or the Sun followed), the zoom by pinching,
    /// whether a finger is down (the terrain is redrawn once it lifts), a marked direction, and the eye raised above the
    /// vantage point.
    @Published var look: Double? {
        didSet { if look != oldValue { update() } }
    }
    @Published var zoom = 1.0 {
        didSet { if zoom != oldValue { update() } }
    }
    @Published var gesturing = false {
        didSet { if gesturing != oldValue { update() } }
    }
    @Published var marker: Double? {
        didSet { if marker != oldValue { updateMarker() } }
    }
    @Published var eyeExtra = 0.0 {
        didSet { if eyeExtra != oldValue { update() } }
    }

    /// The day's moments, for the date they were worked out for (another date's are not shown meanwhile).
    @Published private var momentsOf: (date: LocalDate, moments: HorizonMoments)?
    var moments: HorizonMoments? { momentsOf.flatMap { $0.date == date ? $0.moments : nil } }
    @Published private(set) var freshNetz: Date?
    /// The vantage point the calendar's visible sunrise of the date is seen from (nil until traced).
    private var winner: HorizonSetPoint?
    @Published private(set) var picture: NetzRender?
    @Published private(set) var sky: NetzSky?
    @Published private(set) var now = HorizonLook(heading: 90, fov: 30, centreAlt: 0)
    @Published private(set) var ev: SolarEvent = .sunrise
    @Published private(set) var sunNow: (alt: Double, az: Double)?
    /// The Sun as the readouts describe it, and as drawn (with the last check while a new one is traced).
    @Published private(set) var placement: SunPlacement?
    @Published private(set) var drawnPlacement: SunPlacement?
    @Published private(set) var markerInfo: HorizonMarker?
    @Published private(set) var updating = false
    @Published private(set) var status: String?

    let defaults = UserDefaults.getMyUserDefaults()
    var geo: GeoLocation { GlobalStruct.geoLocation }
    var timeZone: TimeZone { geo.getTimeZone() }
    private(set) var context: ROYZmanimContext?
    /// The server's horizon the picture faces (for the gold line) and the one toward the Sun.
    private(set) var server = ServerHorizon(nil)
    private(set) var sunServer = ServerHorizon(nil)
    private var servers: [String: ServerHorizon] = [:]
    private(set) var renderWidth = 1
    private var size = CGSize.zero
    private var pixelScale: CGFloat = 1
    private var updatingNow = false
    private var observers: [NSObjectProtocol] = []

    private var momentsKey: String?, momentsTask: Task<Void, Never>?, momentsComputing: String?
    private var freshKey: String?, freshTask: Task<Void, Never>?
    private var skyAir: SkyAir?, skyAirKey: String?, skyAirTask: Task<Void, Never>?
    private var settled: HorizonLook?, settleTarget: HorizonLook?, settleTask: Task<Void, Never>?
    private var viewKey: PanoramaView?, renderTask: Task<Void, Never>?
    private var check: HorizonCheck?, checkKey: String?, checkTask: Task<Void, Never>?
    private var lastCheck: (HorizonCheck, ServerHorizon)?, lastCheckKey: String?
    private var anchorBase: (HorizonCheck, ServerHorizon)?, anchorKey: String?, anchorTask: Task<Void, Never>?
    private var anchor: SunAnchor?, anchorHeldKey: String?, anchorTried: String?
    private var sunSide: (facing: SolarEvent, vantage: HorizonSetPoint?)?, markerKey: String?
    private var skyWanted: HorizonSkyRequest?, skyDone: HorizonSkyRequest?, skyTask: Task<Void, Never>?

    init(date: Date) {
        let tz = GlobalStruct.geoLocation.getTimeZone()
        let start = LocalDate(date: date, timeZone: tz)
        self.date = start
        kind = SunriseKind(stored: UserDefaults.getMyUserDefaults().string(forKey: Self.kindKey))
        // today opens at the current time, another day at its sunrise (once it is known)
        time = start == LocalDate.now(timeZone: tz) ? Date() : nil
    }

    var today: LocalDate { LocalDate.now(timeZone: timeZone) }

    /// Another date: today at the current time, another day at its sunrise.
    func show(_ day: LocalDate) {
        date = day
        time = day == today ? Date() : nil
    }

    // MARK: Life cycle

    func start() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: ROYZmanim.statusDidChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.reload() }
            },
            center.addObserver(forName: ROYZmanim.storedDataDidLoad, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.reload() }
            },
            center.addObserver(forName: ROYZmanim.dataSettingsDidChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.loadData() }
            },
            center.addObserver(forName: ROYZmanim.refreshDue, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.loadData() }
            },
        ]
        loadData()
    }

    func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        for task in [momentsTask, freshTask, skyAirTask, settleTask, renderTask, checkTask, anchorTask, skyTask] { task?.cancel() }
        momentsTask = nil; freshTask = nil; skyAirTask = nil; settleTask = nil; renderTask = nil; checkTask = nil; anchorTask = nil; skyTask = nil
        momentsKey = nil; momentsComputing = nil; freshKey = nil; skyAirKey = nil; viewKey = nil; checkKey = nil; anchorKey = nil
        skyDone = nil
    }

    /// The place's data: the stored data while current, else downloaded (the zmanim screen usually has it already).
    func loadData() {
        reload()
        let geo = self.geo, defaults = self.defaults
        Task { [weak self] in
            await ROYZmanim.load(geoLocation: geo, defaults: defaults)
            self?.reload()
        }
    }

    func setSize(_ size: CGSize, scale: CGFloat) {
        guard size != self.size || scale != pixelScale else { return }
        self.size = size
        pixelScale = scale
        update()
    }

    // MARK: The frame

    /// Works out what is shown now and starts whatever it needs (each piece once per what it depends on).
    func update() {
        guard !updatingNow else { return }
        updatingNow = true
        defer { updatingNow = false }
        let geo = self.geo
        let context = self.context ?? refreshContext()
        let contextId = ObjectIdentifier(context).hashValue
        let date = self.date
        updateMoments(context: context, contextId: contextId)
        updateFresh(context: context, contextId: contextId)
        refreshStatus()

        let day = moments
        if time == nil, let d = day, let rise = d.netz ?? d.seaRise { time = rise }
        let t = time
        let lat = geo.getLatitude(), lon = geo.getLongitude()
        let sun = t.map { NetzScene.sun(at: $0, lat: lat, lon: lon) }
        sunNow = sun
        // which way to face: chosen, else by where the Sun is at the moment shown
        let ev = event ?? (sun.map { $0.az >= 180 } == true ? .sunset : .sunrise)
        self.ev = ev
        let evInstant = ev == .sunrise ? day?.netz ?? day?.seaRise : day?.shkia ?? day?.seaSet
        let evAltAz = evInstant.map { NetzScene.sun(at: $0, lat: lat, lon: lon) }
        updateSkyAir(context: context, contextId: contextId, event: ev, at: evInstant)

        guard size.width >= 1, size.height >= 1 else { return }
        let wPx = max(1, Int((size.width * pixelScale).rounded())), hPx = max(1, Int((size.height * pixelScale).rounded()))
        let renderW = max(1, min(wPx, HorizonScene.maxRenderWidth))
        let renderH = max(1, Int(Int64(hPx) * Int64(renderW) / Int64(max(1, wPx))))
        renderWidth = renderW
        let aspect = Double(renderW) / Double(renderH)
        let baseFov = max(HorizonScene.minBaseFovDeg, min(HorizonScene.maxFovDeg, HorizonScene.verticalFovDeg * aspect))
        let fov = max(HorizonScene.minFovDeg, min(HorizonScene.maxFovDeg, baseFov / zoom))
        // facing the direction dragged to, else the event's Sun, or (following) the Sun now
        let heading: Double
        if let l = look { heading = l } else if follow, let s = sun { heading = s.az } else if let e = evAltAz {
            heading = (e.az * 10).rounded() / 10
        } else { heading = ev == .sunrise ? 90 : 270 }
        // following a Sun high in the sky raises the view just enough to keep it followSunAbove of the picture over the
        // horizon's row (the horizon then leaves the picture): a point at altitude a is f * (tan a - tan c) above that row
        let vFov = fov / aspect
        var centreAlt = 0.0
        if follow, let s = sun {
            let tanApp = tan(SkyColors.apparentAltitude(s.alt) * .pi / 180)
            let room = HorizonScene.followSunAbove * Double(hPx) / ((Double(wPx) / 2) / tan(fov / 2 * .pi / 180))
            if tanApp > room { centreAlt = atan(tanApp - room) * 180 / .pi }
        }
        let look = HorizonLook(heading: heading, fov: fov, centreAlt: centreAlt)
        now = look
        settle(look, vFov: vFov)
        let drawn = settled ?? look

        // the terrain for the settled view, from the vantage point serving that direction
        let set = context.horizon
        let facing = HorizonScene.facing(drawn.heading)
        let vantage = HorizonScene.vantage(set, facing, azDeg: drawn.heading, winner: winner)
        let profile = vantage?.horizon(facing)
        server = serverHorizon(vantage, facing)
        let eyeM = vantage.map { $0.height + eyeExtra }
        // the Sun is checked from the vantage point that serves its own direction, whichever way the picture faces
        let sunFacing = sun.map { HorizonScene.facing($0.az) } ?? facing
        let sunVantage = sun.map { HorizonScene.vantage(set, sunFacing, azDeg: $0.az, winner: winner) } ?? vantage
        sunServer = serverHorizon(sunVantage, sunFacing)
        let sunEyeM = sunVantage.map { $0.height + eyeExtra }
        sunSide = (sunFacing, sunVantage)
        updateCheck(context: context, contextId: contextId, event: sunFacing, vantage: sunVantage, eyeM: sunEyeM)

        // drawn wider than the view by a margin each side (the same pixels per degree), so the picture can be moved while
        // the view follows the Sun or is turned, before it is drawn again
        let marginPx = Int((Double(renderW) * HorizonScene.pictureMargin).rounded())
        let drawWidth = renderW + 2 * marginPx
        let wideFov = min(170, 2 * atan(tan(drawn.fov / 2 * .pi / 180) * Double(drawWidth) / Double(renderW)) * 180 / .pi)
        let view = skyAir.map {
            PanoramaView(lat: vantage?.lat ?? lat, lon: vantage?.lon ?? lon, eyeM: eyeM, headingDeg: drawn.heading,
                         centreAltDeg: drawn.centreAlt, horizonFraction: HorizonScene.horizonFraction, hFovDeg: wideFov,
                         width: drawWidth, height: renderH, horizon: profile, terrainKey: SunriseVantage.terrainKey(set), air: $0)
        }
        updatePicture(view)

        // the sky at the moment shown (every few seconds of it), on a small grid stretched over the picture
        if let t = t {
            let second = (t.timeIntervalSince1970 / HorizonScene.skyEveryS).rounded(.down) * HorizonScene.skyEveryS
            requestSky(HorizonSkyRequest(second: second, wPx: wPx, hPx: hPx, heading: heading, centreAlt: centreAlt, fov: fov,
                                         air: skyAir ?? .typical, lightPollution: context.haze?.blpCdM2, elevation: eyeM ?? 0))
        }

        // the day's anchor: at the calendar's sunrise / sunset of the side the Sun is on, from the vantage point serving that
        // direction (not the one serving the Sun now, which changes as it moves), worked out once for the picture's vantage
        let anchorInstant = sunFacing == .sunrise ? day?.netz ?? day?.seaRise : day?.shkia ?? day?.seaSet
        updateAnchor(context: context, contextId: contextId, event: sunFacing, at: anchorInstant, vantage: vantage)
        // while a new vantage point's check is traced, the Sun is drawn with the last one rather than with standard air
        let lastKey = "\(date)|\(sunFacing)|\(eyeExtra)|\(contextId)"
        if lastKey != lastCheckKey { lastCheckKey = lastKey; lastCheck = nil }
        if let c = check { lastCheck = (c, sunServer) }
        let pano = picture?.panorama
        if let s = sun, let t = t {
            let placed = HorizonScene.placeSun(s, at: t, check: check, horizon: sunServer, pano: pano, anchor: anchor)
            placement = placed
            if check == nil, let last = lastCheck {
                drawnPlacement = HorizonScene.placeSun(s, at: t, check: last.0, horizon: last.1, pano: pano, anchor: anchor)
            } else {
                drawnPlacement = placed
            }
        } else {
            placement = nil; drawnPlacement = nil
        }
        updateMarker()
    }

    /// The place's data as the calendar has them now (a new context when newer data came).
    @discardableResult
    private func refreshContext() -> ROYZmanimContext {
        let context = ROYZmanim.calendar(geoLocation: geo, defaults: defaults).context
        self.context = context
        return context
    }

    /// The data may have changed: the calendar's context again, then everything that depends on it.
    private func reload() {
        refreshContext()
        update()
    }

    private func serverHorizon(_ vantage: HorizonSetPoint?, _ event: SolarEvent) -> ServerHorizon {
        guard let v = vantage else { return ServerHorizon(nil) }
        let key = "\(v.lat),\(v.lon),\(v.height)|\(event)|\(context.map { ObjectIdentifier($0).hashValue } ?? 0)"
        if let s = servers[key] { return s }
        if servers.count > 16 { servers = [:] }
        let s = ServerHorizon(v.horizon(event))
        servers[key] = s
        return s
    }

    /// The terrain is drawn for a settled view; in between, the last picture is moved and scaled to the view now (so the
    /// view can follow the Sun smoothly while the time slider moves). It settles once no finger is on the picture and the
    /// view has kept still a moment, or at once when the picture moved would leave much of the view uncovered.
    private func settle(_ look: HorizonLook, vFov: Double) {
        guard let s = settled else { settled = look; return }
        if gesturing { settleTask?.cancel(); settleTarget = nil; return }
        if s == look { settleTask?.cancel(); settleTarget = nil; return }
        if settleTarget == look { return }
        settleTarget = look
        settleTask?.cancel()
        let far = abs(HorizonScene.wrapDeg(look.heading - s.heading)) > look.fov * HorizonScene.resettleShare
            || abs(look.centreAlt - s.centreAlt) > vFov * HorizonScene.resettleShare
        if far { settled = look; settleTarget = nil; return }
        settleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(HorizonScene.settleS * 1_000_000_000))
            guard let self = self, !Task.isCancelled, self.settleTarget == look else { return }
            self.settled = look
            self.settleTarget = nil
            self.update()
        }
    }

    // MARK: The day

    private func updateMoments(context: ROYZmanimContext, contextId: Int) {
        let date = self.date, kind = self.kind, geo = self.geo
        let key = "\(date)|\(kind)|\(contextId)|\(geo.getLatitude()),\(geo.getLongitude())"
        guard key != momentsKey else { return }
        momentsKey = key
        momentsComputing = key
        momentsTask?.cancel()
        momentsTask = Task { [weak self] in
            let m = await Task.detached(priority: .userInitiated) { () -> HorizonMoments in
                let cal = ROYZmanimCalendar(geoLocation: geo, context: context, localDate: date)
                let defaults = UserDefaults.getMyUserDefaults()
                let visible = kind == .fullReveal ? cal.getSunriseFullDisk() : cal.getHaNetz()
                let depressed = AstronomicalCalendar.GEOMETRIC_ZENITH + HorizonScene.rangeDepressionDeg
                return HorizonMoments(alot: cal.getAlotHashachar(defaults: defaults), netz: visible ?? cal.getHaNetzFallback(),
                                      netzVisible: visible != nil && cal.getHaNetz() != nil, seaRise: cal.getSeaLevelSunrise(),
                                      chatzot: cal.getChatzot(), plag: cal.getPlagHamincha(defaults: defaults),
                                      shkia: cal.getListedSunset(), seaSet: cal.getSeaLevelSunset(),
                                      tzet: cal.getTzeitHacochavim(defaults: defaults),
                                      rangeFrom: cal.getSunriseOffsetByDegrees(offsetZenith: depressed),
                                      rangeTo: cal.getSunsetOffsetByDegrees(offsetZenith: depressed))
            }.value
            guard let self = self, !Task.isCancelled, self.momentsKey == key else { return }
            self.momentsComputing = nil
            self.momentsOf = (date, m)
            self.update()
        }
    }

    /// The visible sunrise computed afresh, by the calendar's own calculator and options, and the vantage point it is seen
    /// from (the Sun is then checked from it, so the calendar's own test is level at the time it lists).
    private func updateFresh(context: ROYZmanimContext, contextId: Int) {
        let date = self.date, kind = self.kind, geo = self.geo
        let key = "\(date)|\(kind)|\(contextId)"
        guard key != freshKey else { return }
        freshKey = key
        freshNetz = nil
        winner = nil
        freshTask?.cancel()
        freshTask = Task { [weak self] in
            let r = await Task.detached(priority: .utility) {
                HorizonScene.freshSunrise(context: context, geoLocation: geo, date: date, kind: kind)
            }.value
            guard let self = self, !Task.isCancelled, self.freshKey == key else { return }
            self.freshNetz = r?.time
            self.winner = r?.point
            self.update()
        }
    }

    /// The air at the event's sunrise or sunset, for the sky's colours and the haze over the terrain.
    private func updateSkyAir(context: ROYZmanimContext, contextId: Int, event: SolarEvent, at instant: Date?) {
        let date = self.date, geo = self.geo
        let key = "\(date)|\(event)|\(instant?.timeIntervalSince1970 ?? -1)|\(contextId)"
        guard key != skyAirKey else { return }
        skyAirKey = key
        skyAirTask?.cancel()
        let environment = ROYZmanim.provider.loader.env
        skyAirTask = Task { [weak self] in
            let air = await Task.detached(priority: .utility) {
                await NetzScene.skyAir(context: context, lat: geo.getLatitude(), lon: geo.getLongitude(), date: date, event: event,
                                       at: instant, environment: environment)
            }.value
            guard let self = self, !Task.isCancelled, self.skyAirKey == key else { return }
            if air != self.skyAir { self.skyAir = air; self.update() }
        }
    }

    // MARK: The calendar's check

    /// The calendar's air and thresholds for this date, event and vantage point (traced the first time, off the main thread).
    private func updateCheck(context: ROYZmanimContext, contextId: Int, event: SolarEvent, vantage: HorizonSetPoint?, eyeM: Double?) {
        let date = self.date, geo = self.geo, extra = eyeExtra
        let key = "\(date)|\(event)|\(vantage?.lat ?? .nan)|\(vantage?.lon ?? .nan)|\(eyeM ?? .nan)|\(contextId)"
        guard key != checkKey else { return }
        checkKey = key
        check = nil
        checkTask?.cancel()
        checkTask = Task { [weak self] in
            let c = await Task.detached(priority: .userInitiated) {
                HorizonScene.check(context: context, place: geo, date: date, event: event, vantage: vantage, eyeExtraM: extra, thresholds: true)
            }.value
            guard let self = self, !Task.isCancelled, self.checkKey == key else { return }
            self.check = c
            self.update()
        }
    }

    /// The day's anchor: its base (the calendar's air for the vantage point serving the Sun's side at the calendar's
    /// sunrise / sunset), then the anchor itself, worked out once per base and picture vantage point with the first picture.
    private func updateAnchor(context: ROYZmanimContext, contextId: Int, event: SolarEvent, at instant: Date?, vantage: HorizonSetPoint?) {
        let date = self.date, geo = self.geo, extra = eyeExtra, winner = self.winner
        let key = "\(date)|\(event)|\(instant?.timeIntervalSince1970 ?? -1)|\(extra)|\(contextId)|\(SunriseVantage.terrainKey(context.horizon) ?? "")"
            + "|\(winner.map { "\($0.lat),\($0.lon),\($0.height)" } ?? "")"
        if key != anchorKey {
            anchorKey = key
            anchorBase = nil
            anchorTask?.cancel()
            if let instant = instant {
                anchorTask = Task { [weak self] in
                    let base = await Task.detached(priority: .utility) { () -> (HorizonCheck, ServerHorizon)? in
                        guard let v = HorizonScene.anchorVantage(context: context, place: geo, event: event, at: instant, winner: winner) else { return nil }
                        let c = HorizonScene.check(context: context, place: geo, date: date, event: event, vantage: v, eyeExtraM: extra, thresholds: false)
                        return (c, ServerHorizon(v.horizon(event)))
                    }.value
                    guard let self = self, !Task.isCancelled, self.anchorKey == key else { return }
                    self.anchorBase = base
                    self.update()
                }
            }
        }
        let heldKey = "\(key)|\(anchorBase != nil)|\(vantage?.lat ?? .nan),\(vantage?.lon ?? .nan)"
        if heldKey != anchorHeldKey { anchorHeldKey = heldKey; anchor = nil; anchorTried = nil }
        if anchor == nil, let base = anchorBase, let pano = picture?.panorama {
            let tried = "\(pano.view.headingDeg)|\(pano.view.hFovDeg)|\(pano.view.width)|\(pano.complete)|\(pano.preview)"
            guard tried != anchorTried else { return }
            anchorTried = tried
            anchor = HorizonScene.anchor(at: instant, check: base.0, horizon: base.1, pano: pano)
        }
    }

    // MARK: The picture and the sky

    private func updatePicture(_ view: PanoramaView?) {
        guard let view = view else {
            if viewKey != nil || picture != nil { renderTask?.cancel(); renderTask = nil; viewKey = nil; picture = nil }
            return
        }
        guard view != viewKey else { return }
        viewKey = view
        renderTask?.cancel()
        renderTask = NetzViewModel.render(view) { [weak self] p, image in
            guard let self = self, self.viewKey == view else { return }
            self.picture = NetzRender(panorama: p, image: image)
            self.update()
        }
    }

    /// One sky at a time, always the newest asked for: while the slider is dragged the moments passed over are skipped.
    private func requestSky(_ request: HorizonSkyRequest) {
        skyWanted = request
        guard skyTask == nil, request != skyDone else { return }
        let geo = self.geo
        skyTask = Task { [weak self] in
            let image = await Task.detached(priority: .userInitiated) { () -> NetzSky? in
                let im = NetzScene.sky(at: Date(timeIntervalSince1970: request.second), lat: geo.getLatitude(), lon: geo.getLongitude(),
                                       timeZone: geo.getTimeZone(), air: request.air, elevationM: request.elevation,
                                       lightPollutionBlp: request.lightPollution, widthPx: request.wPx, heightPx: request.hPx,
                                       headingDeg: request.heading, centreAltDeg: request.centreAlt,
                                       horizonFraction: HorizonScene.horizonFraction, fovDeg: request.fov)
                return NetzViewModel.image(im).map { NetzSky(image: $0, ground: im.ground, groundColour: im.groundColour) }
            }.value
            guard let self = self, !Task.isCancelled else { return }
            self.skyTask = nil
            self.skyDone = request
            if let image = image { self.sky = image }
            if let wanted = self.skyWanted, wanted != request { self.requestSky(wanted) }
        }
    }

    // MARK: The marked direction and the status

    /// What the marked direction's ridge is: drawn, and (where the server has it) as the calendar traces it, from the vantage
    /// point the Sun is checked from when the mark is on the Sun's side of the sky.
    private func updateMarker() {
        guard let m = marker else { markerKey = nil; if markerInfo != nil { markerInfo = nil }; return }
        let vantage = sunSide.flatMap { HorizonScene.facing(m) == $0.facing ? $0.vantage : nil }
        let key = "\(m)|\(context.map { ObjectIdentifier($0).hashValue } ?? 0)|\(picture?.panorama.view.hashValue ?? 0)|"
            + "\(picture?.panorama.complete ?? false)|\(picture?.panorama.preview ?? false)|\(check.map { ObjectIdentifier($0).hashValue } ?? 0)|\(vantage.map { "\($0.lat),\($0.lon),\($0.height)" } ?? "")|\(winner.map { "\($0.lat),\($0.lon),\($0.height)" } ?? "")"
        guard key != markerKey else { return }
        markerKey = key
        let info = HorizonScene.marker(azDeg: m, set: context?.horizon, pano: picture?.panorama, checkVantage: vantage, check: check,
                                       winner: winner)
        if info != markerInfo { markerInfo = info }
    }

    /// The weather, terrain or visible sunrise is still loading for the date shown: the times may still move.
    private func refreshStatus() {
        let text = ROYZmanim.statusText(geoLocation: geo, defaults: defaults)
        let busy = text != nil || momentsComputing != nil
        if busy != updating { updating = busy }
        let shown = busy ? text ?? ROYZmanim.calculatingSunriseText : nil
        if shown != status { status = shown }
    }

    // MARK: Gestures

    /// The view's focal length (points) now.
    var focal: Double { Double(size.width) / 2 / tan(now.fov / 2 * .pi / 180) }

    /// Turns the view by a drag of dx points.
    func pan(by dx: Double) {
        guard dx != 0 else { return }
        follow = false
        look = HorizonScene.norm((look ?? now.heading) - dx / focal * 180 / .pi)
    }

    /// Zooms to `z`, within the field of view's limits.
    func pinch(to z: Double) {
        guard size.width >= 1, size.height >= 1 else { return }
        let aspect = Double(size.width / size.height)
        let base = max(HorizonScene.minBaseFovDeg, min(HorizonScene.maxFovDeg, HorizonScene.verticalFovDeg * aspect))
        zoom = max(base / HorizonScene.maxFovDeg, min(base / HorizonScene.minFovDeg, z))
    }

    /// A tap: marks that direction (a tap on the mark clears it).
    func tap(atX x: Double, slop: Double) {
        let w = Double(size.width), f = focal
        if let m = marker {
            let mx = w / 2 + f * tan(max(-89, min(89, HorizonScene.wrapDeg(m - now.heading))) * .pi / 180)
            if abs(mx - x) < slop { marker = nil; return }
        }
        marker = HorizonScene.norm(now.heading + atan((x - w / 2) / f) * 180 / .pi)
    }

    func resetView() {
        look = nil
        zoom = 1
    }

    /// Faces an event (no longer following the Sun).
    func face(_ e: SolarEvent) {
        follow = false
        look = nil
        event = e
    }

    func toggleFollow() {
        look = nil
        follow.toggle()
    }

    /// The time slider's ends: from the Sun 19.8 degrees below the horizon in the morning to the same in the evening (where
    /// it never sinks that far: alot / tzet, else a sunrise and sunset an hour and a half out).
    func range(around t: Date) -> (from: Date, to: Date)? {
        guard let d = moments else { return nil }
        let from = d.rangeFrom ?? d.alot ?? (d.seaRise ?? t).addingTimeInterval(-5400)
        let to = d.rangeTo ?? d.tzet ?? (d.seaSet ?? t).addingTimeInterval(5400)
        return (from, max(to, from.addingTimeInterval(1)))
    }

    /// The vantage points are known (the eye can be raised above them).
    var vantageKnown: Bool { !(context?.horizon?.points.isEmpty ?? true) }

    var terrainKey: String? { SunriseVantage.terrainKey(context?.horizon) }
}

struct HorizonView: View {
    @StateObject private var viewModel: HorizonViewModel
    @Environment(\.displayScale) private var displayScale
    @State private var showReadouts = false
    @State private var dragStart: (time: Date, x: CGFloat)?
    @State private var lastDragX: CGFloat = 0
    @State private var panned = false
    @State private var pinchStart: Double?

    init(date: Date) {
        _viewModel = StateObject(wrappedValue: HorizonViewModel(date: date))
    }

    private var names: ZmanimTimeNames { ZmanimTimeNames(defaults: viewModel.defaults) }

    var body: some View {
        GeometryReader { outer in
            if outer.size.width > outer.size.height {
                // landscape: the picture beside the controls
                HStack(spacing: 0) {
                    picture
                    ScrollView { controls }
                        .frame(width: min(420, outer.size.width * 0.42))
                        .background(.regularMaterial)
                }
            } else {
                VStack(spacing: 0) {
                    picture
                    controls
                        .frame(maxWidth: 640)
                        .frame(maxWidth: .infinity)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(.regularMaterial)
                }
            }
        }
        .navigationTitle(Text("Horizon"))
        .navigationBarTitleDisplayMode(.inline)
        .horizonNavigationBar()
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text("Horizon").font(.headline)
                    Text(verbatim: viewModel.geo.getLocationName()).font(.caption).foregroundColor(.white.opacity(0.85)).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { viewModel.resetView() } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .disabled(viewModel.look == nil && viewModel.zoom == 1)
                .accessibilityLabel(Text("Reset view"))
                Menu {
                    Picker("Count down to", selection: $viewModel.kind) {
                        ForEach(SunriseKind.allCases, id: \.self) { k in
                            Text(k.title).tag(k)
                        }
                    }
                } label: {
                    Image(systemName: viewModel.kind == .fullReveal ? "sun.max" : "sunrise")
                }
                .accessibilityLabel(Text("Count down to"))
                .accessibilityValue(Text(viewModel.kind.title))
            }
        }
        .sheet(isPresented: $showReadouts) {
            HorizonReadouts(viewModel: viewModel)
                .horizonSheetDetents()
        }
        .onAppear { viewModel.start() }
        .onDisappear { viewModel.stop() }
    }

    // MARK: The picture

    private var picture: some View {
        ZStack {
            GeometryReader { g in
                let size = g.size
                Canvas { context, canvasSize in
                    draw(in: &context, size: canvasSize)
                }
                .contentShape(Rectangle())
                .gesture(dragGesture)
                .simultaneousGesture(pinchGesture)
                .accessibilityElement()
                .accessibilityLabel(Text("Horizon"))
                .accessibilityValue(Text(verbatim: accessibilityValue))
                .accessibilityAdjustableAction { direction in
                    let step = viewModel.now.fov / 4
                    switch direction {
                    case .increment: viewModel.follow = false; viewModel.look = HorizonScene.norm(viewModel.now.heading + step)
                    case .decrement: viewModel.follow = false; viewModel.look = HorizonScene.norm(viewModel.now.heading - step)
                    @unknown default: break
                    }
                }
                .accessibilityAction(named: Text("Reset view")) { viewModel.resetView() }
                .onAppear { viewModel.setSize(size, scale: displayScale) }
                .onChange(of: size) { viewModel.setSize($0, scale: displayScale) }
            }
            .background(NetzSceneLayout.nightSky)
            .clipped()
            .horizonPictureFullBleed()
            pictureOverlays
        }
    }

    private var accessibilityValue: String {
        var parts = [String(format: "%.1f°", viewModel.now.heading)]
        if let s = viewModel.placement {
            parts.append(String(format: "%.2f°", s.centre))
        }
        if let m = viewModel.markerInfo { parts.append(markerText(m)) }
        return parts.joined(separator: ", ")
    }

    /// Drag: turn (all the way round); a tap marks that direction (a tap on the mark clears it); a long press clears the mark.
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                if dragStart == nil {
                    dragStart = (Date(), drag.startLocation.x)
                    lastDragX = drag.startLocation.x
                    panned = false
                    viewModel.gesturing = true
                }
                if !panned && hypot(drag.translation.width, drag.translation.height) > 6 { panned = true }
                if panned {
                    viewModel.pan(by: Double(drag.location.x - lastDragX))
                    lastDragX = drag.location.x
                }
            }
            .onEnded { drag in
                let start = dragStart
                dragStart = nil
                viewModel.gesturing = pinchStart != nil
                guard !panned, let start = start else { return }
                if Date().timeIntervalSince(start.time) >= 0.5 {
                    viewModel.marker = nil
                } else {
                    viewModel.tap(atX: Double(drag.location.x), slop: 24)
                }
            }
    }

    /// Pinch: zoom (within the field of view's limits).
    private var pinchGesture: some Gesture {
        MagnificationGesture()
            .onChanged { scale in
                if pinchStart == nil { pinchStart = viewModel.zoom; viewModel.gesturing = true }
                viewModel.pinch(to: (pinchStart ?? 1) * Double(scale))
            }
            .onEnded { _ in
                pinchStart = nil
                viewModel.gesturing = dragStart != nil
            }
    }

    @ViewBuilder
    private var pictureOverlays: some View {
        ZStack {
            if viewModel.picture == nil {
                VStack(spacing: 12) {
                    ProgressView().progressViewStyle(CircularProgressViewStyle(tint: .white)).scaleEffect(1.3)
                    Text("Drawing the terrain…").font(.callout).foregroundColor(.white)
                }
                .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 2)
                .accessibilityElement(children: .combine)
            }
            VStack(spacing: 8) {
                if let m = viewModel.markerInfo {
                    // the marked direction: what its ridge is (the button clears the mark)
                    Button { viewModel.marker = nil } label: {
                        HStack(spacing: 8) {
                            Text(verbatim: markerText(m)).font(.caption.monospacedDigit()).lineLimit(2)
                            Image(systemName: "xmark.circle.fill").font(.caption).opacity(0.7).accessibilityHidden(true)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                    }
                    .accessibilityHint(Text("Clear the mark"))
                }
                Spacer()
                if viewModel.updating, let status = viewModel.status {
                    HStack(spacing: 10) {
                        ProgressView().progressViewStyle(CircularProgressViewStyle(tint: .white))
                        Text(status).font(.footnote)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .accessibilityElement(children: .combine)
                }
                HStack {
                    if viewModel.picture != nil {
                        Text(serverCovers ? LocalizedStringKey("Server horizon") : LocalizedStringKey("Drawn terrain"))
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    Spacer()
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 34)
            .foregroundColor(.white)
            .environment(\.colorScheme, .dark)
        }
    }

    /// The label at the bottom: about the Sun while it is in the picture, else about the middle of the picture.
    private var serverCovers: Bool {
        let now = viewModel.now
        if let s = viewModel.sunNow, abs(HorizonScene.wrapDeg(s.az - now.heading)) < now.fov / 2 {
            return viewModel.sunServer.at(s.az) != nil
        }
        return viewModel.server.at(now.heading) != nil
    }

    private func markerText(_ m: HorizonMarker) -> String {
        var parts = [String(format: "%.2f°", m.azimuthDeg)]
        if let d = m.drawnDeg { parts.append(String(format: "drawn %@".localized(), String(format: "%.2f°", d))) }
        if let c = m.calendarDeg { parts.append(String(format: "calendar %@".localized(), String(format: "%.3f°", c))) }
        if let km = m.distanceKm, let h = m.heightM { parts.append(String(format: "%.1f km, %.0f m", km, h)) }
        return parts.joined(separator: "  ·  ")
    }

    /// The sky, the Sun behind the terrain, the terrain as lit now, the ridge, the mark, and a compass along the bottom.
    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let rect = CGRect(origin: .zero, size: size)
        if let sky = viewModel.sky {
            context.draw(Image(decorative: sky.image, scale: 1).interpolation(.high), in: rect)
        } else {
            context.fill(Path(rect), with: .color(NetzSceneLayout.nightSky))
        }
        let look = viewModel.now
        let fNow = Double(size.width) / 2 / tan(look.fov / 2 * .pi / 180)
        if let picture = viewModel.picture {
            drawPicture(picture, in: &context, size: size, look: look, fNow: fNow)
        }
        // a compass along the bottom, for the view now: ticks finer as the view narrows, every other one labelled
        let tick = HorizonScene.compassTicks.first { look.fov / $0 <= 12 } ?? HorizonScene.compassTicks[HorizonScene.compassTicks.count - 1]
        var k = Int(((look.heading - look.fov / 2) / tick).rounded(.down))
        while Double(k) * tick <= look.heading + look.fov / 2 {
            let a = Double(k) * tick
            let x = CGFloat(Double(size.width) / 2 + fNow * tan(max(-89, min(89, HorizonScene.wrapDeg(a - look.heading))) * .pi / 180))
            let major = k % 2 == 0
            var line = Path()
            line.move(to: CGPoint(x: x, y: size.height - (major ? 16 : 10)))
            line.addLine(to: CGPoint(x: x, y: size.height - 4))
            context.stroke(line, with: .color(.white.opacity(0.6)), lineWidth: 1)
            if major {
                let label = tick >= 1 ? "\(Int(HorizonScene.norm(a.rounded()).rounded()))°" : String(format: "%.1f°", HorizonScene.norm(a))
                context.draw(Text(verbatim: label).font(.system(size: 11)).foregroundColor(.white),
                             at: CGPoint(x: x, y: size.height - 18), anchor: .bottom)
            }
            k += 1
        }
    }

    /// The picture drawn for the settled view, moved and scaled to the view now (the same once it settles): turned, zoomed,
    /// and raised or lowered (a view raised by d puts everything f * tan(d) lower). It is drawn wider than the view (a
    /// margin each side): its middle is the view's middle.
    private func drawPicture(_ picture: NetzRender, in context: inout GraphicsContext, size: CGSize, look: HorizonLook, fNow: Double) {
        let pano = picture.panorama, pv = pano.view
        let scale = size.width / CGFloat(viewModel.renderWidth)
        let f = pv.focal
        let zf = CGFloat(fNow / (f * Double(scale)))
        let ox = CGFloat(pv.width - viewModel.renderWidth) / 2 * scale
        let shift = CGFloat(fNow * tan(max(-80, min(80, HorizonScene.wrapDeg(pv.headingDeg - look.heading))) * .pi / 180))
        let lift = CGFloat(fNow * (tan(look.centreAlt * .pi / 180) - tan(pv.centreAltDeg * .pi / 180)))
        let pivot = CGPoint(x: size.width / 2, y: size.height * CGFloat(HorizonScene.horizonFraction))
        var c = context
        c.translateBy(x: shift, y: lift)
        c.translateBy(x: pivot.x, y: pivot.y)
        c.scaleBy(x: zf, y: zf)
        c.translateBy(x: -pivot.x, y: -pivot.y)
        c.translateBy(x: -ox, y: 0)

        // the Sun behind the terrain (drawn first, so the ridge hides what is below it), flattened as the air flattens it
        if let s = viewModel.drawnPlacement, s.top > -1.5, let p = pv.project(azDeg: s.azimuth, altDeg: s.drawnCentre) {
            let r = CGFloat(max(4, f * tan(SkyColors.sunRadiusDeg * .pi / 180))) * scale
            let ry = r * CGFloat(max(0.5, min(1, s.drawnHalfHeight / SkyColors.sunRadiusDeg)))
            let centre = CGPoint(x: CGFloat(p.x) * scale, y: CGFloat(p.y) * scale)
            let glow = Gradient(colors: [Color(red: 1, green: 0.84, blue: 0.4, opacity: 0.6), Color(red: 1, green: 0.84, blue: 0.4, opacity: 0)])
            c.fill(Path(ellipseIn: CGRect(x: centre.x - r * 4, y: centre.y - r * 4, width: r * 8, height: r * 8)),
                   with: .radialGradient(glow, center: centre, startRadius: r * 0.9, endRadius: r * 4))
            c.fill(Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - ry, width: 2 * r, height: 2 * ry)),
                   with: .radialGradient(Gradient(colors: [Color(red: 1, green: 0.98, blue: 0.91), Color(red: 1, green: 0.69, blue: 0.18)]),
                                         center: centre, startRadius: r * 0.55, endRadius: r))
        }

        // the terrain as lit now: dimmer, and greyer in night vision
        let ground = viewModel.sky?.ground ?? PhysicalSky.minGround
        let groundColour = viewModel.sky?.groundColour ?? 0
        c.drawLayer { layer in
            layer.addFilter(.saturation(groundColour))
            layer.addFilter(.colorMultiply(Color(white: ground)))
            layer.draw(Image(decorative: picture.image, scale: 1).interpolation(.medium),
                       in: CGRect(x: 0, y: 0, width: CGFloat(pv.width) * scale, height: size.height))
        }

        // the ridge: the Netz screen's gold line (with its thin dark edge) where the server has the horizon the calendar
        // computes with; a faint dashed line where it is only the drawn terrain
        let server = viewModel.server
        var gold = Path(), dashed = Path()
        var inGold = false, inDashed = false
        var x: CGFloat = 0
        let noTerrain = Double(pv.height) - 0.5
        while x <= CGFloat(pv.width) * scale {
            let top = pano.skyline(atX: Double(x / scale))
            if top < noTerrain {
                let p = CGPoint(x: x, y: CGFloat(top) * scale)
                if server.at(pv.azimuth(atX: Double(x / scale))) != nil {
                    if inGold { gold.addLine(to: p) } else { gold.move(to: p) }
                    if inDashed { dashed.addLine(to: p) }
                    inGold = true; inDashed = false
                } else {
                    if inDashed { dashed.addLine(to: p) } else { dashed.move(to: p) }
                    if inGold { gold.addLine(to: p) }
                    inGold = false; inDashed = true
                }
            } else {
                inGold = false; inDashed = false
            }
            x += 2
        }
        c.stroke(dashed, with: .color(.white.opacity(0.6)), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        c.stroke(gold, with: .color(Color(red: 0.49, green: 0.18, blue: 0.07, opacity: 0.8)),
                 style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
        c.stroke(gold, with: .color(Color(red: 0.96, green: 0.71, blue: 0)),
                 style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

        // the marked direction: a white pin standing on the ridge (or on the horizon where no terrain was drawn)
        if let m = viewModel.marker {
            let ridgeAlt = pano.skylineAlt(azDeg: m)
            if let p = pv.project(azDeg: m, altDeg: ridgeAlt ?? 0) {
                let centre = CGPoint(x: CGFloat(p.x) * scale, y: CGFloat(p.y) * scale)
                let px = 1 / zf
                var pin = Path()
                pin.move(to: centre)
                pin.addLine(to: CGPoint(x: centre.x, y: centre.y - 40 * px))
                c.stroke(pin, with: .color(.white), style: StrokeStyle(lineWidth: 1.5 * px, dash: ridgeAlt == nil ? [4 * px, 3 * px] : []))
                c.fill(Path(ellipseIn: CGRect(x: centre.x - 5 * px, y: centre.y - 5 * px, width: 10 * px, height: 10 * px)),
                       with: .color(.black.opacity(0.35)))
                c.fill(Path(ellipseIn: CGRect(x: centre.x - 3.5 * px, y: centre.y - 3.5 * px, width: 7 * px, height: 7 * px)),
                       with: .color(.white))
            }
        }
    }

    // MARK: The controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(selection: Binding(get: { viewModel.ev }, set: { viewModel.face($0) })) {
                Text("Sunrise").tag(SolarEvent.sunrise)
                Text("Sunset").tag(SolarEvent.sunset)
            } label: { EmptyView() }
            .pickerStyle(.segmented)

            HStack(alignment: .firstTextBaseline) {
                DatePicker(selection: Binding(get: { viewModel.date.atTime(seconds: 12 * 3600, timeZone: viewModel.timeZone) },
                                              set: { viewModel.show(LocalDate(date: $0, timeZone: viewModel.timeZone)) }),
                           displayedComponents: .date) { Text("Date") }
                    .labelsHidden()
                    .datePickerStyle(.compact)
                    .environment(\.timeZone, viewModel.timeZone)
                Spacer()
                Text(verbatim: timeText(viewModel.time) ?? "--:--:--")
                    .font(.system(.title, design: .default).weight(.light).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityLabel(Text("Time"))
            }

            if let t = viewModel.time, let range = viewModel.range(around: t) {
                let span = range.to.timeIntervalSince(range.from)
                Slider(value: Binding(get: { min(span, max(0, t.timeIntervalSince(range.from))) },
                                      set: { viewModel.time = range.from.addingTimeInterval($0.rounded()) }),
                       in: 0...span) { Text("Time") }
                    .accessibilityValue(Text(verbatim: timeText(t) ?? ""))
                HStack(spacing: 6) {
                    ForEach([(-600.0, "−10m"), (-60, "−1m"), (-10, "−10s"), (10, "+10s"), (60, "+1m"), (600, "+10m")], id: \.0) { step in
                        Button { viewModel.time = t.addingTimeInterval(step.0) } label: {
                            Text(verbatim: step.1).font(.caption.monospacedDigit()).lineLimit(1).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            HStack(spacing: 8) {
                followButton
                if viewModel.date != viewModel.today {
                    Button { viewModel.show(viewModel.today) } label: { Text("Today") }
                        .buttonStyle(.bordered)
                }
                Spacer()
                Button { showReadouts = true } label: {
                    Label("Readouts", systemImage: "list.bullet.rectangle")
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.regular)

            if let day = viewModel.moments, let t = viewModel.time {
                // jump to a zman
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(zmanim(day), id: \.0) { z in
                            zmanButton(z.0, at: z.1, selected: abs(z.1.timeIntervalSince(t)) < 1)
                        }
                    }
                }
            }

            Text(verbatim: NetzView.imageryCredit)
                .font(.system(size: 9))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var followButton: some View {
        if viewModel.follow {
            Button { viewModel.toggleFollow() } label: { Label("Follow sun", systemImage: "scope") }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .accessibilityAddTraits(.isSelected)
        } else {
            Button { viewModel.toggleFollow() } label: { Label("Follow sun", systemImage: "scope") }
                .buttonStyle(.bordered)
        }
    }

    @ViewBuilder
    private func zmanButton(_ name: String, at date: Date, selected: Bool) -> some View {
        if selected {
            Button { viewModel.time = date } label: { Text(verbatim: name) }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .accessibilityAddTraits(.isSelected)
        } else {
            Button { viewModel.time = date } label: { Text(verbatim: name) }
                .buttonStyle(.bordered)
        }
    }

    private func zmanim(_ day: HorizonMoments) -> [(String, Date)] {
        let n = names
        let list: [(String, Date?)] = [(n.getAlotString(), day.alot), (n.getHaNetzString(), day.netz), (n.getChatzotString(), day.chatzot),
                                       (n.getPlagHaminchaString(), day.plag), (n.getSunsetString(), day.shkia),
                                       (n.getTzaitHacochavimString(), day.tzet)]
        return list.compactMap { z in z.1.map { (z.0, $0) } }
    }

    private func timeText(_ date: Date?) -> String? {
        date?.format(defaults: viewModel.defaults, timezone: viewModel.timeZone, secondTreatment: .alwaysDisplay)
    }
}

/// What the picture says about the Sun at the moment shown, as a grouped list.
struct HorizonReadouts: View {
    @ObservedObject var viewModel: HorizonViewModel
    @Environment(\.dismiss) private var dismiss

    private var names: ZmanimTimeNames { ZmanimTimeNames(defaults: viewModel.defaults) }

    var body: some View {
        NavigationView {
            List {
                let s = viewModel.placement
                let day = viewModel.moments
                Section {
                    row("Air", Text(air(s)))
                    row("Sun altitude, true / apparent", Text(verbatim: "\(deg(s?.trueAlt)) / \(deg(s?.centre))"))
                    row("Refraction · azimuth", Text(verbatim: "\(s.map { String(format: "%.1f′", ($0.centre - $0.trueAlt) * 60) } ?? "—") · \(deg(s?.azimuth, 1))"))
                    row("Ridge altitude · distance", Text(verbatim: "\(deg(s?.ridge)) · ")
                        + (s?.ridgeKm.map { Text(verbatim: String(format: "%.1f km", $0)) } ?? Text("no server data")))
                    // the picture's own ridge toward the Sun: far from the server's (terrain tiles near the eye standing above
                    // it, in flat places), the Sun is drawn against the picture's but decided against the server's
                    if let drawn = s?.drawnRidge, let ridge = s?.ridge {
                        row("Ridge in the picture", Text(verbatim: deg(drawn))
                            .foregroundColor(abs(drawn - ridge) > HorizonScene.drawnRidgeWarnDeg ? .red : .primary))
                    }
                    // the limb the kind of sunrise is decided by: the top (Any Peak) or the bottom (Full Reveal)
                    let full = viewModel.kind == .fullReveal
                    let limb = s.map { full ? $0.bottom : $0.top }
                    let diff = limb.flatMap { l in s?.ridge.map { l - $0 } }
                    row(full ? "Sun's bottom vs ridge" : "Sun's top vs ridge", margin(diff))
                    // the same limb by the calendar's own numbers: its Sun position, radius and thresholds, in true degrees
                    let calLimb = s.flatMap { p in p.calTrue.flatMap { c in p.calRadius.map { full ? c - $0 : c + $0 } } }
                    let calDiff = calLimb.flatMap { l in s?.calThreshold.map { l - $0 } }
                    row("Same, by the calendar's own test", margin(calDiff))
                }
                Section {
                    let kindName = (viewModel.kind == .fullReveal ? "Full Solar-Reveal Sunrise (HB)" : "Any-Peak Sunrise (ROY, YY)").localized()
                    if viewModel.ev == .sunrise {
                        if day?.netzVisible == true {
                            row(verbatim: "\(names.getHaNetzString()) (\(kindName))", Text(verbatim: time(day?.netz)))
                        }
                        if let fresh = viewModel.freshNetz {
                            row(verbatim: String(format: "%@, computed now".localized(), "\(names.getHaNetzString()) (\(kindName))"),
                                Text(verbatim: time(fresh)))
                        }
                        row(verbatim: "\(names.getHaNetzString()) (\(names.getMishorString()))", Text(verbatim: time(day?.seaRise)))
                    } else {
                        row(verbatim: names.getSunsetString(), Text(verbatim: time(day?.shkia)))
                        row(verbatim: "\(names.getSunsetString()) (\(names.getMishorString()))", Text(verbatim: time(day?.seaSet)))
                    }
                    row("Source", s?.calendarAir == true
                        ? Text("Server horizon") + Text(verbatim: viewModel.terrainKey.map { " · \($0)" } ?? "")
                        : Text("Drawn terrain"))
                    if viewModel.picture?.panorama.complete == false {
                        row("Terrain tiles", Text("partly from AWS"))
                    }
                }
                // the eye raised above the server's vantage point: the picture and the Sun move, the calendar's times don't
                if viewModel.vantageKnown {
                    Section {
                        Picker(selection: $viewModel.eyeExtra) {
                            ForEach(HorizonScene.eyeStepsM, id: \.self) { m in
                                Text(verbatim: m == 0 ? "+0" : String(format: "+%.0f m", m)).tag(m)
                            }
                        } label: { Text("Eye above the vantage point") }
                        .pickerStyle(.segmented)
                    } header: {
                        Text("Eye above the vantage point")
                    } footer: {
                        if viewModel.eyeExtra != 0 {
                            Text(verbatim: String(format: "The eye is %@ higher than the calendar's vantage point: the picture and the Sun move with it, the calendar's times don't.".localized(),
                                                  String(format: "%.0f m", viewModel.eyeExtra)))
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(Text("Readouts"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Text("Done") }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func row(_ label: LocalizedStringKey, _ value: Text) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
            Spacer(minLength: 12)
            value.font(.body.monospacedDigit()).foregroundColor(.secondary).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func row(verbatim label: String, _ value: Text) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: label)
            Spacer(minLength: 12)
            value.font(.body.monospacedDigit()).foregroundColor(.secondary).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func air(_ s: SunPlacement?) -> LocalizedStringKey {
        guard let s = s, s.calendarAir || s.weather else { return "Standard (calendar's not ready)" }
        return s.weather ? "Calendar's (that day's weather)" : "Calendar's (standard model)"
    }

    private func deg(_ v: Double?, _ digits: Int = 2) -> String {
        v.map { String(format: "%.\(digits)f°", $0) } ?? "—"
    }

    private func time(_ date: Date?) -> String {
        date?.format(defaults: viewModel.defaults, timezone: viewModel.timeZone, secondTreatment: .alwaysDisplay) ?? "—"
    }

    /// A limb's margin over the ridge (deg): above or below by it (green or red), or level with it when it rounds to 0.000.
    private func margin(_ d: Double?) -> Text {
        guard let d = d else { return Text(verbatim: "—") }
        let text: Text
        if abs(d) < 0.0005 {
            text = Text("level with it")
        } else {
            text = Text(verbatim: String(format: (d > 0 ? "above by %@" : "below by %@").localized(), String(format: "%.3f°", abs(d))))
        }
        return text.foregroundColor(d > -0.0005 ? .green : .red)
    }
}

private extension View {
    /// The readouts at half height first, pulled up for all of them (iOS 16; before it, a full sheet).
    @ViewBuilder
    func horizonSheetDetents() -> some View {
        if #available(iOS 16.0, *) {
            self.presentationDetents([.medium, .large])
        } else {
            self
        }
    }

    /// The navigation bar over the picture, on a dark material so its title reads over any sky (iOS 16; before it, the bar's own).
    @ViewBuilder
    func horizonNavigationBar() -> some View {
        if #available(iOS 16.0, *) {
            self.toolbarBackground(.ultraThinMaterial, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
        } else {
            self
        }
    }

    /// The picture up under the navigation bar where its title can be made light over it (iOS 16).
    @ViewBuilder
    func horizonPictureFullBleed() -> some View {
        if #available(iOS 16.0, *) {
            self.ignoresSafeArea(.container, edges: .top)
        } else {
            self
        }
    }
}
