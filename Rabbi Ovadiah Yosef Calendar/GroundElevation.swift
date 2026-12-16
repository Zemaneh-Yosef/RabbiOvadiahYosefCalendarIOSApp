//
//  GroundElevation.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  The ground elevation of a place, from the ROYZmanim refraction server's terrain (hanetz.royzmanim.com: the terrain its
//  horizons and the sunrise / sunset base levels are computed from), as the Android app finds it (c0a05ef). When the server
//  has no answer, the AWS Terrain Tiles stand in: stored as temporary, used at once, and replaced once the server answers.
//

import Foundation
import ROYZmanimKit

enum GroundElevation {
    /// Where a location's stored elevation ("elevation" + name) came from, kept beside it under this prefix + name:
    /// `sourceServer` (the server's terrain), `sourceAWS` (the AWS Terrain Tiles standing in while the server had no answer:
    /// used, but asked of the server again) or `sourceUser` (typed in, or Mishor). A stored elevation without one predates
    /// this and may be from an elevation service used before: it is looked up again.
    static let sourceKeyPrefix = "elevationSource:"
    static let sourceServer = "hanetz"
    static let sourceAWS = "aws"
    static let sourceUser = "user"
    /// With an AWS stand-in: when the server expected its tile for the location to be ready (epoch seconds, from its 503
    /// "computing" etaS), prefix + name. Absent when it gave no estimate, or once its height is stored.
    static let readyAtKeyPrefix = "elevationServerReadyAt:"
    /// Posted on the main thread, with the location's name as the object, when a location's stored elevation is replaced by
    /// a better one (the server's for AWS's stand-in): the screens showing it recompute.
    static let didChange = Notification.Name("GroundElevationDidChange")

    /// Whether the location has an elevation that is final: from the server, or set by the user. False when there is none,
    /// only a stand-in (`hasTemporaryElevation`), or one stored before the source was kept (from an older elevation service).
    static func hasElevation(_ defaults: UserDefaults, _ name: String) -> Bool {
        let source = defaults.string(forKey: sourceKeyPrefix + name)
        return defaults.object(forKey: "elevation" + name) != nil && (source == sourceServer || source == sourceUser)
    }

    /// Whether the location's elevation is AWS's stand-in: use it now, and ask the server again in the background.
    static func hasTemporaryElevation(_ defaults: UserDefaults, _ name: String) -> Bool {
        defaults.object(forKey: "elevation" + name) != nil && defaults.string(forKey: sourceKeyPrefix + name) == sourceAWS
    }

    /// Whether the location has an elevation to use now (final or temporary); anything else is looked up.
    static func hasUsableElevation(_ defaults: UserDefaults, _ name: String) -> Bool {
        hasElevation(defaults, name) || hasTemporaryElevation(defaults, name)
    }

    /// Records that the location's stored elevation was set by the user (typed in, or Mishor): it is not looked up again.
    static func markSetByUser(_ defaults: UserDefaults, _ name: String) {
        defaults.set(sourceUser, forKey: sourceKeyPrefix + name)
        defaults.removeObject(forKey: readyAtKeyPrefix + name)
    }

    /// When the server expects its own height for a location with a stand-in, nil if it gave no estimate.
    static func serverReadyAt(_ defaults: UserDefaults, _ name: String) -> Date? {
        defaults.object(forKey: readyAtKeyPrefix + name) == nil ? nil : Date(timeIntervalSince1970: defaults.double(forKey: readyAtKeyPrefix + name))
    }

    // MARK: Looking it up

    /// The lookup itself: the server's ground height, else AWS's as temporary, else nothing stored (not even a zero, so a later
    /// lookup asks again). AWS's never replaces the server's or the user's height. Calls back once on `queue` with the
    /// elevation stored for the location afterwards, nil if there is none.
    static func lookUpAndStore(_ defaults: UserDefaults, name: String, latitude: Double, longitude: Double,
                               queue: DispatchQueue = .main, completion: @escaping (Double?) -> Void) {
        Task.detached(priority: .utility) {
            let tiles = TerrainTiles(cacheDirectory: ROYZmanim.cacheDirectory, decodeImagery: nil)
            let ground = await tiles.ground(lat: latitude, lon: longitude)
            // while the server can't be reached, the elevation setting falls back to its old default (Android 66a82ca)
            if let reached = tiles.serverReached { ServerReachability.report(reached) }
            let stored = store(ground, defaults, name, latitude, longitude)
            queue.async { completion(stored) }
        }
    }

    private static func store(_ ground: TerrainTiles.Ground?, _ defaults: UserDefaults, _ name: String, _ latitude: Double, _ longitude: Double) -> Double? {
        let key = "elevation" + name
        let current = defaults.object(forKey: key) == nil ? nil : defaults.double(forKey: key)
        guard let ground, ground.metres.isFinite else { return current }// neither answered
        if !ground.fromServer && hasElevation(defaults, name) { return current }// never replace the server's (or the user's) height with AWS's
        let meters = max(0, (ground.metres * 100).rounded() / 100)
        // a height already in use (AWS's stand-in, or one from before the source was kept) that this one replaces
        let before = current
        defaults.set(meters, forKey: key)
        defaults.set(ground.fromServer ? sourceServer : sourceAWS, forKey: sourceKeyPrefix + name)
        if !ground.fromServer, let eta = ground.serverEtaS {
            defaults.set(Date().timeIntervalSince1970 + Double(eta), forKey: readyAtKeyPrefix + name)
        } else {
            defaults.removeObject(forKey: readyAtKeyPrefix + name)
        }
        if ground.fromServer {
            retries.clear(name)
        } else {
            scheduleRetry(defaults, name, latitude, longitude, ground.retryAfterS)
        }
        if let before, before != meters {
            DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: name) }// the screens recompute their times
        }
        return meters
    }

    // MARK: Asking the server again

    /// Without a word from the server (unreachable, or no tile), how long until it is asked again.
    private static let retryWithoutEstimateS: TimeInterval = 10 * 60
    /// At most this many retries are scheduled per location from the server's estimates (a run of re-estimates stops).
    private static let maxScheduledRetries = 20

    /// Per location: when the server is next worth asking, and how many retries were scheduled from its estimates.
    private final class Retries: @unchecked Sendable {
        private let lock = NSLock()
        private var nextTry: [String: Date] = [:]
        private var scheduled: [String: Int] = [:]
        func clear(_ name: String) { lock.lock(); nextTry[name] = nil; scheduled[name] = nil; lock.unlock() }
        func setNextTry(_ name: String, _ at: Date) { lock.lock(); nextTry[name] = at; lock.unlock() }
        func isTooSoon(_ name: String) -> Bool { lock.lock(); defer { lock.unlock() }; return nextTry[name].map { Date() < $0 } ?? false }
        func countScheduled(_ name: String) -> Int { lock.lock(); defer { lock.unlock() }; scheduled[name, default: 0] += 1; return scheduled[name]! }
    }
    private static let retries = Retries()

    /// When the location's stored elevation is AWS's stand-in, asks the server again in the background (no sooner than it said
    /// its tile would be ready, else every ten minutes) and stores its answer; `didChange` then tells the screens. Returns at once.
    static func refreshTemporary(_ defaults: UserDefaults, name: String, latitude: Double, longitude: Double) {
        guard hasTemporaryElevation(defaults, name), !retries.isTooSoon(name) else { return }
        retries.setNextTry(name, Date().addingTimeInterval(retryWithoutEstimateS))// no second try meanwhile
        lookUpAndStore(defaults, name: name, latitude: latitude, longitude: longitude, queue: .global(qos: .utility)) { _ in }
    }

    /// After AWS stood in: when the server said it is making the tile, it is asked again at the time it gave (retryAfterS; it
    /// keeps making the tile meanwhile); otherwise only on a later resolution, after ten minutes.
    private static func scheduleRetry(_ defaults: UserDefaults, _ name: String, _ latitude: Double, _ longitude: Double, _ retryAfterS: Int?) {
        guard let retryAfterS else {
            retries.setNextTry(name, Date().addingTimeInterval(retryWithoutEstimateS))
            return
        }
        let delay = TimeInterval(max(3, min(600, retryAfterS)))
        retries.setNextTry(name, Date().addingTimeInterval(delay))
        if retries.countScheduled(name) > maxScheduledRetries { return }// left to the next resolutions
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) {
            if hasTemporaryElevation(defaults, name) {
                lookUpAndStore(defaults, name: name, latitude: latitude, longitude: longitude, queue: .global(qos: .utility)) { _ in }
            }
        }
    }
}
