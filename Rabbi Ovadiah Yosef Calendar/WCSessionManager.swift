//
//  WCSessionManager.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by Elyahu Jacobi on 2/14/25.
//

import Foundation
import KosherSwift
import ROYZmanimKit
import WatchConnectivity

class WCSessionManager: NSObject, WCSessionDelegate, ObservableObject {
    static let shared = WCSessionManager() // Singleton instance
    
    @Published var receivedMessage: String = "" // Data to update SwiftUI views

    private override init() {
        super.init()
        setupSession()
    }

    private func setupSession() {
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    /// Settings waiting for the session to finish activating.
    private var pendingSettings: [String: Any]?

    /// Sends the settings the watch needs. The application context keeps only the latest copy and is delivered whenever the
    /// watch app next runs, even if it was closed; a message is also sent so a watch app that is open now updates right away.
    func sendSettings(locationName: String, jewishYear: Int) {
        guard WCSession.isSupported() else { return }
        let settings = WCSessionManager.watchSettings(locationName: locationName, jewishYear: jewishYear)
        guard WCSession.default.activationState == .activated else {
            pendingSettings = settings
            return
        }
        send(settings)
    }

    private func send(_ settings: [String: Any]) {
        guard WCSession.default.isPaired && WCSession.default.isWatchAppInstalled else { return }
        do {
            try WCSession.default.updateApplicationContext(settings)
        } catch {
            print("WCSession Error: \(error.localizedDescription)")
        }
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(settings, replyHandler: nil) { error in
                print("WCSession Error: \(error.localizedDescription)")
            }
        }
    }

    /// Every setting the watch reads (its own screen plus the shared ZmanimFactory, ZmanimTimeNames, ZmanimDataSettings and Extensions code).
    /// Number settings that have no value on the phone are left out, so the watch also uses its defaults for them.
    static func watchSettings(locationName: String, jewishYear: Int) -> [String: Any] {
        let defaults = UserDefaults.getMyUserDefaults()
        var settings: [String: Any] = [:]
        let boolKeys = ["useElevation", "showSeconds", "inIsrael", "LuachAmudeiHoraah", "isZmanimInHebrew", "isZmanimEnglishTranslated",
                        "isZmanimAmericanized", "alwaysShowMishorSunrise", "showPreferredMisheyakirZman", "showWhenShabbatChagEnds",
                        "showRegularWhenShabbatChagEnds", "showRTWhenShabbatChagEnds", "overrideAHEndShabbatTime", "overrideRTZman",
                        "showTzeitLChumra", "alwaysShowRT", "showShabbatMevarchim", "showShmita", "setElevationToLastKnownLocation",
                        "ShowElevatedSunrise", "useZipcode", "useAdvanced", "useLocation1", "useLocation2", "useLocation3", "useLocation4", "useLocation5"]
        for key in boolKeys {
            settings[key] = defaults.bool(forKey: key)
        }
        settings[ZmanimDataSwitch.useRefractionData] = defaults.useRefractionData // these default to on, so not bool(forKey:)
        settings[ZmanimDataSwitch.useTerrainData] = defaults.useTerrainData
        settings[ZmanimDataSwitch.useHazeTzet] = defaults.useHazeTzet
        if let userChoice = defaults.useElevationUserChoice { // left out when the user never chose (the watch then removes it)
            settings[ElevationSetting.userChoiceKey] = userChoice
        }
        if let table = WatchZmanimSync.latestTable { // the weather-dependent times the phone computed (see WatchZmanimSync)
            settings[SyncedZmanim.defaultsKey] = table
        }
        for key in ["tekufaOpinion", "plagOpinion", "candleLightingOffset", "shabbatOffset", "endOfShabbatOpinion"] where defaults.object(forKey: key) != nil {
            settings[key] = defaults.integer(forKey: key)
        }
        var stringKeys = ["locationName", "lastKnownLocation", "timezone", "advancedLN", "advancedTimezone"]
        var doubleKeys = ["lat", "long", "advancedLat", "advancedLong"]
        for number in 1...5 {
            stringKeys += ["location\(number)", "location\(number)Timezone"]
            doubleKeys += ["location\(number)Lat", "location\(number)Long"]
        }
        for key in stringKeys {
            settings[key] = defaults.string(forKey: key) ?? ""
        }
        for key in doubleKeys {
            settings[key] = defaults.double(forKey: key)
        }
        for key in ["elevation" + locationName, NotificationManager.lastDeviceLatKey, NotificationManager.lastDeviceLongKey,
                    NotificationManager.lastDeviceNameKey, NotificationManager.lastDeviceTimezoneKey] where defaults.object(forKey: key) != nil {
            settings[key] = defaults.object(forKey: key)
        }
        return settings
    }

    // Receive message from Watch
    func session(_ session: WCSession, didReceiveMessage message: [String : Any]) {
        DispatchQueue.main.async {
            if let text = message["message"] as? String {
                self.receivedMessage = text
            }
        }
    }

    // Required WCSession delegate methods
    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async {
            if state == .activated, let settings = self.pendingSettings {
                self.pendingSettings = nil
                self.send(settings)
            }
        }
    }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) {
        WCSession.default.activate()
    }
}

/// Keeps the watch showing the phone's times (Android's WatchZmanimSync). The watch has no weather, terrain or haze data, so
/// after each load the phone computes every weather-dependent time the watch's list shows (each ZmanimFactory row, under
/// the key ZmanimFactory asks `ZmanimTimeSource` for) for its place, from yesterday to 30 days ahead, and sends the table
/// with the settings (`WCSessionManager.sendSettings`, the application context). The watch shows these where the table
/// covers its place and date (`SyncedZmanim`), and computes the rest itself.
enum WatchZmanimSync {
    static let daysBefore = 1
    static let daysAfter = 30

    /// The last table built (main thread); sent with every `sendSettings`.
    private(set) static var latestTable: String?

    /// Builds the table for the place in the background, then (on the main thread, when it changed) calls `send`.
    /// Nothing happens without a paired watch that has the app.
    static func refresh(geoLocation: GeoLocation, defaults: UserDefaults, send: @escaping () -> Void) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isPaired, WCSession.default.isWatchAppInstalled else { return }
        let geoLocation = geoLocation.copy()
        DispatchQueue.global(qos: .utility).async {
            let table = WatchZmanimSync.buildTable(geoLocation: geoLocation, defaults: defaults)
            DispatchQueue.main.async {
                guard let table = table, table != WatchZmanimSync.latestTable else { return }
                WatchZmanimSync.latestTable = table
                send()
            }
        }
    }

    /// The table for a place from the data in memory or stored (SyncedZmanim's format).
    static func buildTable(geoLocation: GeoLocation, defaults: UserDefaults) -> String? {
        let calendar = ROYZmanim.calendar(geoLocation: geoLocation, defaults: defaults)
        let today = calendar.localDate
        var days: [String: Any] = [:]
        for offset in -daysBefore...daysAfter {
            let date = today.plusDays(offset)
            calendar.localDate = date
            let jewishCalendar = JewishCalendar(workingDate: calendar.workingDate, timezone: geoLocation.getTimeZone(),
                                                inIsrael: defaults.bool(forKey: "inIsrael"), useModernHolidays: true)
            let times = ZmanimTimeSource(recording: true)
            // the rows the watch's list asks for (ContentView.updateZmanimList: the defaults, not the weekly view)
            _ = ZmanimFactory.addZmanim(list: [], defaults: defaults, zmanimCalendar: calendar, jewishCalendar: jewishCalendar, timeSource: times)
            days[date.description] = times.recorded ?? [:]
        }
        let table: [String: Any] = [
            "v": SyncedZmanim.version,
            "lat": geoLocation.getLatitude(),
            "lon": geoLocation.getLongitude(),
            "tz": geoLocation.getTimeZone().identifier,
            "days": days,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: table, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
