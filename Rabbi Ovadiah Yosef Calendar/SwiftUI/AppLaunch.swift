//
//  AppLaunch.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  What happens when the app opens, in order:
//  1. SceneDelegate, before any view: `loadKnownPlace` (so every tab has a place for its sunset, whichever opens first) and the
//     Home Screen shortcut, if one was used.
//  2. The first frame: only SplashView, which continues the launch screen, so that its tree grows at once. Then the tabs are built
//     under it, while it keeps growing; the splash stays until they are there. The zemanim tab is a shimmer
//     (ZmanimPlaceholder) at first, because building the real list takes far longer; it is seen if the splash is skipped early.
//     The shortcuts have no splash: they are the quick way in.
//  3. ZmanimView replaces it. It asks for the phone's location and the weather, and updates its rows in place as they arrive.
//     As soon as it has a place, and with it today's date and times, the splash is cut short. How long all this took is
//     how long the tree grows the next time (LaunchTime).
//  If the app opened on another tab, ZmanimView doesn't exist until its own is opened: `openedOnAnotherTab` does the part of 3
//  that can't wait.
//

import SwiftUI
import CoreLocation
import KosherSwift
import ROYZmanimKit

/// A page that can be opened from outside the app's own screens (Siri, see SiriPage).
enum AppPage: Equatable {
    case limudim, zmanim, netz, molad, jerusalemDirection, horizon, location, elevation, settings
    /// The siddur's list, or one of its prayers, by the name `GlobalStruct.chosenPrayer` has for it.
    case siddur(prayer: String?)

    var tab: Int {
        switch self {
        case .limudim: return TabRouter.limudim
        case .siddur: return TabRouter.siddur
        default: return TabRouter.zmanim
        }
    }
}

/// The selected tab, shared so a Home Screen shortcut or Siri can choose it.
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

    /// A page for its tab to open, now or when the tab is first built; the tab clears it.
    @Published var requestedPage: AppPage?

    /// Opens a page, over whatever is open. Before the setup there is only the setup.
    func open(_ page: AppPage) {
        guard UserDefaults.getMyUserDefaults().bool(forKey: "isSetup") else { return }
        openedByShortcut = true
        requestedPage = page
        selectedTab = page.tab
        if page.tab != Self.zmanim && !zmanimAreReady { AppLaunch.openedOnAnotherTab() }
    }

    func zmanimAreShown() {
        guard !zmanimAreReady else { return }
        // called before the list is on screen: let it be drawn first
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            self.zmanimAreReady = true
            LaunchTime.appIsReady()
        }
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
        let geoLocation = geoLocation(of: place, defaults)
        ROYZmanim.currentGeoLocation = geoLocation
        GlobalStruct.geoLocation = geoLocation
    }

    static func geoLocation(of place: KnownPlace, _ defaults: UserDefaults) -> GeoLocation {
        // Same name and elevation rules as ZmanimView.resolveElevation, without its lookups.
        let name = place.name.isEmpty ? "Lat: \(place.latitude) Long: \(place.longitude)" : place.name
        var elevation = 0.0
        if place.name.isEmpty && defaults.bool(forKey: "setElevationToLastKnownLocation") {
            elevation = defaults.double(forKey: "elevation" + (defaults.string(forKey: "lastKnownLocation") ?? ""))
        } else if defaults.bool(forKey: "useElevation") && GroundElevation.hasUsableElevation(defaults, name) {
            elevation = defaults.double(forKey: "elevation" + name)
        }
        return GeoLocation(locationName: name, latitude: place.latitude, longitude: place.longitude, elevation: elevation,
                           timeZone: place.timeZone.corrected())
    }
}
