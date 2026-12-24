//
//  AppLaunch.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  What happens when the app opens, in order:
//  1. SceneDelegate, before any view: `loadKnownPlace` (so every tab has a place for its sunset, whichever opens first) and the
//     Home Screen shortcut, if one was used.
//  2. The first frame: SplashView continues the launch screen while the app is built under it. The zemanim tab is a shimmer
//     (ZmanimPlaceholder) at first, because building the real list takes far longer; it is seen if the splash is skipped early.
//     The shortcuts have no splash: they are the quick way in.
//  3. ZmanimView replaces it. It asks for the phone's location and the weather, and updates its rows in place as they arrive.
//     As soon as it has a place, and with it today's date and times, the splash is cut short.
//  If the app opened on another tab, ZmanimView doesn't exist until its own is opened: `openedOnAnotherTab` does the part of 3
//  that can't wait.
//

import SwiftUI
import CoreLocation
import KosherSwift
import ROYZmanimKit

/// The selected tab, shared so a Home Screen shortcut can choose it.
final class TabRouter: ObservableObject {
    static let shared = TabRouter()
    static let limudim = 1, zmanim = 2, siddur = 3
    /// The tab of each shortcut in Info.plist (UIApplicationShortcutItems), by its type.
    private static let shortcuts = ["siddur": siddur, "limudim": limudim]

    @Published var selectedTab = TabRouter.zmanim
    /// A shortcut was used: the splash is not shown.
    @Published private(set) var openedByShortcut = false
    /// The zemanim tab shows today's date and times: the splash is cut short.
    @Published private(set) var zmanimAreReady = false

    func zmanimAreShown() {
        guard !zmanimAreReady else { return }
        // called before the list is on screen: let it be drawn first
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.zmanimAreReady = true }
    }

    /// Opens the tab of a Home Screen shortcut. False if it is not one of ours.
    func open(_ shortcut: UIApplicationShortcutItem) -> Bool {
        guard let tab = Self.shortcuts[shortcut.type] else { return false }
        openedByShortcut = true
        selectedTab = tab
        return true
    }
}

enum AppLaunch {
    /// Sets the chosen place, or the last one the phone was found at. Nothing is asked of the phone or the network.
    static func loadKnownPlace() {
        let defaults = UserDefaults.getMyUserDefaults()
        let place = KnownPlace.saved(in: defaults)
        if let place { show(place, defaults) }
        GlobalStruct.jewishCalendar = JewishCalendar(workingDate: GlobalStruct.userChosenDate, timezone: (place?.timeZone ?? .current).corrected(),
                                                     inIsrael: defaults.bool(forKey: "inIsrael"), useModernHolidays: true)
    }

    /// Asks the phone where it is now (unless the user chose a place) and sets today's notifications if they are not set.
    /// Location permission is not asked for here: that belongs to the zemanim tab.
    static func openedOnAnotherTab() {
        let defaults = UserDefaults.getMyUserDefaults()
        guard defaults.bool(forKey: "isSetup") else { return }
        NotificationManager.instance.setNotificationsIfNotDoneToday()
        guard KnownPlace.followsDevice(defaults),
              [.authorizedAlways, .authorizedWhenInUse].contains(LocationManager.shared.manager.authorizationStatus) else { return }
        LocationManager.shared.getUserLocation { location in
            guard let location else { return }
            LocationManager.shared.resolveLocationName(with: location) { name in
                guard KnownPlace.followsDevice(defaults) else { return } // a place was chosen meanwhile
                let name = name ?? NotificationManager.savedDeviceLocationName(near: location) ?? ""
                let coordinate = location.coordinate, timeZone = TimeZone.current.corrected()
                NotificationManager.saveLastDeviceLocation(latitude: coordinate.latitude, longitude: coordinate.longitude, timeZone: timeZone, name: name)
                show(KnownPlace(name: name, latitude: coordinate.latitude, longitude: coordinate.longitude, timeZone: timeZone, followsDevice: true), defaults)
            }
        }
    }

    private static func show(_ place: KnownPlace, _ defaults: UserDefaults) {
        // Same name and elevation rules as ZmanimView.resolveElevation, without its lookups.
        let name = place.name.isEmpty ? "Lat: \(place.latitude) Long: \(place.longitude)" : place.name
        var elevation = 0.0
        if place.name.isEmpty && defaults.bool(forKey: "setElevationToLastKnownLocation") {
            elevation = defaults.double(forKey: "elevation" + (defaults.string(forKey: "lastKnownLocation") ?? ""))
        } else if defaults.bool(forKey: "useElevation") && GroundElevation.hasUsableElevation(defaults, name) {
            elevation = defaults.double(forKey: "elevation" + name)
        }
        let geoLocation = GeoLocation(locationName: name, latitude: place.latitude, longitude: place.longitude, elevation: elevation,
                                      timeZone: place.timeZone.corrected())
        ROYZmanim.currentGeoLocation = geoLocation
        GlobalStruct.geoLocation = geoLocation
    }
}
