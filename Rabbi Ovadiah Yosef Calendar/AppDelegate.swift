//
//  AppDelegate.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by Elyahu on 2/20/23.
//

import UIKit
import KosherSwift
import BackgroundTasks
import CoreLocation
import ROYZmanimKit
import WidgetKit

class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        ROYZmanim.readsStoredDataInBackground = true // the stored weather and terrain are read off the main thread
        ROYZmanimContext.defersMainThreadTraces = true
        // Override point for customization after application launch.
        UNUserNotificationCenter.current().delegate = self
        if #available(iOS 26.0, *) {
            ZmanAlarms.register()
        }
        AppPage.open = { TabRouter.shared.open($0) }
        if #available(iOS 17.0, *) {
            SiddurSearch.updateIfNeeded()
        }
        NotificationManager.onFinish = { YearCalendar.updateIfNeeded() } // they are set again whenever the settings or the place change
        UIApplication.shared.applicationIconBadgeNumber = 0
        BGTaskScheduler.shared.register(forTaskWithIdentifier: AppDelegate.refreshTaskIdentifier, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            AppDelegate.handleRefresh(refreshTask)
        }
        AppDelegate.scheduleRefresh()
        SignificantLocationMonitor.shared.startIfNeeded() // also needed when iOS relaunches the app in the background for a location change
        return true
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        ROYZmanim.provider.clearMemory() // the place on screen keeps its own
    }

    // MARK: Background refresh

    /// Listed in Info.plist under BGTaskSchedulerPermittedIdentifiers ($(PRODUCT_BUNDLE_IDENTIFIER)).
    static let refreshTaskIdentifier = Bundle.main.bundleIdentifier ?? "com.elyjacobi.Rabbi-Ovadiah-Yosef-Calendar"

    /// Asks iOS to wake the app now and then to set the notifications, for people who rarely open it and have no widget.
    /// iOS decides when (and whether) it runs; this is only the earliest time.
    static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 60 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    static func handleRefresh(_ task: BGAppRefreshTask) {
        scheduleRefresh()
        let lock = NSLock()
        var completed = false
        func complete(_ success: Bool) {
            lock.lock()
            defer { lock.unlock() }
            if completed {
                return
            }
            completed = true
            task.setTaskCompleted(success: success)
        }
        task.expirationHandler = {
            complete(false)
        }
        NotificationManager.instance.setNotificationsIfNotDoneToday {
            WidgetZmanimSync.whenSaved { complete(true) }
        }
    }

    // MARK: UISceneSession Lifecycle

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // Called when a new scene session is being created.
        // Use this method to select a configuration to create the new scene with.
        return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }

    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        // Called when the user discards a scene session.
        // If any sessions were discarded while the application was not running, this will be called shortly after application:didFinishLaunchingWithOptions.
        // Use this method to release any resources that were specific to the discarded scenes, as they will not return.
    }
    
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Display the notification when the app is in the foreground; one whose time was only corrected stays in the list
        completionHandler(notification.request.content.interruptionLevel == .passive ? [.list] : [.banner, .sound, .badge, .list])
    }
    
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.actionIdentifier == NotificationManager.birkatHalevanaSaidAction || response.actionIdentifier == NotificationManager.birkatHalevanaSkipAction {
            if let month = response.notification.request.content.userInfo["birkatHalevanaMonth"] as? String {
                UserDefaults.getMyUserDefaults().set(month, forKey: NotificationManager.birkatHalevanaDoneMonthKey)
            }
            // The app may only be running in the background for this button, so wait until the reminders are rescheduled.
            await withCheckedContinuation { continuation in
                NotificationManager.instance.initializeLocationObjectsAndSetNotifications(completion: { continuation.resume() }, deviceLocation: .saved)
            }
            return
        }
        if response.actionIdentifier == OmerCount.countedAction || response.actionIdentifier == OmerCount.laterAction {
            guard let key = response.notification.request.content.userInfo[OmerCount.nightKey] as? String, let night = OmerCount.Night(key: key) else { return }
            if response.actionIdentifier == OmerCount.countedAction {
                OmerCount.markCounted(night)
                WidgetCenter.shared.reloadTimelines(ofKind: "omer")
            } else if response.notification.date.timeIntervalSinceNow > -20 * 60 * 60 { // on an old reminder, that night has passed
                await OmerCount.remindLater(of: night)
            }
            return
        }
        NotificationManager.instance.initializeLocationObjectsAndSetNotifications()
        if response.actionIdentifier == "omerAction" {
            let storyboard = UIStoryboard(name: "Main", bundle: nil)
            let newViewController = storyboard.instantiateViewController(withIdentifier: "Omer") as! OmerViewController
            newViewController.omerDay = response.notification.request.content.userInfo["omerDay"] as? Int
            newViewController.modalPresentationStyle = .fullScreen
            presentWhenActive(newViewController)
        }
    }

    private func presentWhenActive(_ viewController: UIViewController) {
        if let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
           var topViewController = (scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first)?.rootViewController {
            while let presented = topViewController.presentedViewController {
                topViewController = presented
            }
            topViewController.present(viewController, animated: true, completion: nil)
            return
        }
        // the token is set after the closure is made, so the closure reads it through a box instead of capturing a var
        let observer = ObserverToken()
        observer.token = NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { [weak self] _ in
            if let token = observer.token {
                NotificationCenter.default.removeObserver(token)
                observer.token = nil
            }
            self?.presentWhenActive(viewController)
        }
    }
}

/// Holds a block observer's token so the block can remove itself. It's only touched on the main queue (the observer is
/// added there and delivers there), which is why it can be unchecked Sendable.
private final class ObserverToken: @unchecked Sendable {
    var token: NSObjectProtocol?
}

/// Sets the notifications again after a big move (a flight or a long drive) when they follow the device location, since they
/// are calculated in advance for the place where they were set. iOS wakes the app for these location changes even when it is closed.
final class SignificantLocationMonitor: NSObject, CLLocationManagerDelegate {
    static let shared = SignificantLocationMonitor()

    /// Moving less than this keeps the notifications as they are.
    static let rescheduleDistance: CLLocationDistance = 20_000
    private static let latitudeKey = "lastNotificationsLatitude"
    private static let longitudeKey = "lastNotificationsLongitude"
    private static let timeZoneKey = "lastNotificationsTimeZone"

    private let manager = CLLocationManager()
    private let defaults = UserDefaults.getMyUserDefaults()

    override init() {
        super.init()
        manager.delegate = self
    }

    /// Watches for big moves only while the notifications follow the device location and the app may use the location in the background.
    func startIfNeeded() {
        let usesSavedLocation = ["useAdvanced", "useZipcode", "useLocation1", "useLocation2", "useLocation3", "useLocation4", "useLocation5"]
            .contains { defaults.bool(forKey: $0) }
        if !usesSavedLocation && CLLocationManager.significantLocationChangeMonitoringAvailable() && manager.authorizationStatus == .authorizedAlways {
            manager.startMonitoringSignificantLocationChanges()
        } else {
            manager.stopMonitoringSignificantLocationChanges()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        let timeZone = TimeZone.current.identifier
        if defaults.object(forKey: Self.latitudeKey) != nil && defaults.object(forKey: Self.longitudeKey) != nil {
            let last = CLLocation(latitude: defaults.double(forKey: Self.latitudeKey), longitude: defaults.double(forKey: Self.longitudeKey))
            if last.distance(from: location) < Self.rescheduleDistance && defaults.string(forKey: Self.timeZoneKey) == timeZone {
                return
            }
        }
        // Keep running in the background until the notifications are set.
        var backgroundTask = UIBackgroundTaskIdentifier.invalid
        let endBackgroundTask = {
            if backgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTask)
                backgroundTask = .invalid
            }
        }
        backgroundTask = UIApplication.shared.beginBackgroundTask(expirationHandler: endBackgroundTask)
        // Use the location iOS just gave us instead of waiting for another fix, and remember it only once the notifications are set,
        // so a run that was cut short is tried again on the next location change.
        NotificationManager.instance.initializeLocationObjectsAndSetNotifications(completion: {
            DispatchQueue.main.async {
                self.defaults.set(location.coordinate.latitude, forKey: Self.latitudeKey)
                self.defaults.set(location.coordinate.longitude, forKey: Self.longitudeKey)
                self.defaults.set(timeZone, forKey: Self.timeZoneKey)
                endBackgroundTask()
            }
        }, deviceLocation: .given(LocationManager.steady(location)))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print(error)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        startIfNeeded()
    }
}
