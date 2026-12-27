//
//  Notifications.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by Elyahu on 5/3/23.
//

import Foundation
import KosherSwift
import ROYZmanimKit
import UserNotifications
import UIKit
import CoreLocation
import SunCalc
#if canImport(WidgetKit) && os(iOS)
import WidgetKit
#endif

/// A zman reminder that rings as an alarm.
struct ZmanAlarm {
    let zman: String // the zman's name in the settings
    let date: Date
    let title: String
    /// On Shabbat and Yom Tov: a silent alarm takes its place after a minute.
    let stopsByItself: Bool
}

class NotificationManager : NSObject, UNUserNotificationCenterDelegate {
    
    static let instance = NotificationManager()
    let defaults = UserDefaults.getMyUserDefaults()
    let notificationCenter = UNUserNotificationCenter.current()
    
    var locationName = ""
    var lat: Double = 0
    var long: Double = 0
    var elevation: Double = 0
    var timezone: TimeZone = TimeZone.current
    
    var amountOfNotificationsSet = 0
    let amountOfPossibleNotifications = 63 // really 64 but programming
    let maxDaysToLookAhead = 365

    private var zmanimCalendar = ROYZmanimCalendar(geoLocation: GeoLocation())
    private var jewishCalendar = JewishCalendar()
    
    var notificationsAreBeingSet:Bool = false
    var lastOmerNotification:Bool = false
    /// What was still waiting when this run removed everything.
    private var removedNotifications = Set<String>()
    /// The zman reminders that were set and given, shared by the app and the widgets, which both set them (app group).
    private static let zmanRemindersKey = "zmanReminders"

    /// All scheduling work runs here so it never blocks the UI. Everything that touches the calendars and the
    /// location fields of this class happens on this queue.
    private let workQueue = DispatchQueue(label: "NotificationManager.work", qos: .utility)
    /// Where the device is, for a run that follows the device location.
    enum DeviceLocationSource {
        /// Ask for a fresh GPS fix (the app is open).
        case live
        /// A location iOS already gave us (a significant location change).
        case given(CLLocation)
        /// The last device location the app found, so a background run doesn't wait for a GPS fix it may not get.
        case saved
    }

    private struct RunOptions {
        /// The run was started only to pick up an elevation that was just looked up, so it must not start another lookup run.
        var onlyForElevation: Bool
        var deviceLocation: DeviceLocationSource
    }

    /// The run in progress.
    private var currentRun = RunOptions(onlyForElevation: false, deviceLocation: .live)
    /// Set when someone asks for notifications while they are already being set (e.g. a settings toggle), so we run once more afterwards with the new settings.
    private var nextRun: RunOptions?
    /// Callers waiting for the current run, and any rerun it leads to, to finish.
    private var completions: [() -> Void] = []
    private var runIsAboutToStart = false
    private var waitingForElevation = false
    private var deviceLocationShortName: (fullName: String, shortName: String)?
    static let combineRequestsWindow: TimeInterval = 2

    /// The last day the notifications were set, shared by the app, the widgets and the background refresh (app group).
    static let lastScheduledDayKey = "lastTimeNotificationsWereUpdated"

    /// When a run started, in any process (app, widget or background refresh), so another process doesn't start one at the same time.
    static let runStartedAtKey = "notificationsRunStartedAt"
    /// A run that started longer ago than this is treated as finished (its process was likely stopped).
    static let runTimeout: TimeInterval = 120
    static let runOwnerKey = "notificationsRunOwner"
    private static let processRunID = UUID().uuidString
    static let otherProcessRetryDelay: TimeInterval = 5

    static func todayString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }
    
    func requestAuthorization() {
        notificationCenter.requestAuthorization(options: [.alert, .badge, .sound, .carPlay]) {(success, error) in}
    }

    /// A trigger for an exact moment. Without a time zone the date components float, so after the phone changes time zone
    /// (a flight) a notification fired at the same clock time in the new zone instead of at the zman.
    private func trigger(at date: Date) -> UNCalendarNotificationTrigger {
        var components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        components.timeZone = Calendar.current.timeZone
        return UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
    }

    /// The location's short time zone name (e.g. "EST" or "GMT+2"), so someone who has travelled can tell the time is not for where they are now.
    private func timeZoneName(at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "z"
        formatter.timeZone = timezone
        return formatter.string(from: date)
    }

    fileprivate func scheduleDailyNotification() {
        let content = UNMutableNotificationContent()
        content.title = "Jewish Special Day".localized()
        content.sound = .default
        content.body = "Today is ".localized() + jewishCalendar.getSpecialDay(addOmer: false)

        if amountOfNotificationsSet == amountOfPossibleNotifications - 1 {// if this is the last notification being set
            content.body = content.body.appending(" / Last notification until the app is opened again.".localized())
        }

        //So... Ideally, I wanted to make the notifications like the android version that fires at sunrise/sunset everyday. But it seems like Apple/IOS does not not allow different trigger times for local notifications in the background. And apparently there is no way to run any code in the background while the app is closed. So there is no way to update the notifications unless the user interacts with the application. Best I can do is set the notifications in advanced for a week. Not what I wanted, but it'll have to do until Apple adds more options to local notifications or lets developers run background tasks/threads while the app is closed.
        let notificationTrigger = trigger(at: zmanimCalendar.getSunriseBasedOnElevationSetting() ?? zmanimCalendar.getSunTransit() ?? Date()) // no sunrise during polar day/night: use solar noon so it still fires that day

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: notificationTrigger)
        if content.body != "Today is ".localized() {//avoid scheduling notifications that are not going to be displayed
            notificationCenter.add(request)
            amountOfNotificationsSet+=1
        }
    }

    /// Removes every pending notification and waits until iOS has really removed them.
    /// removeAllPendingNotificationRequests() returns right away, and iOS can process it after the notifications we add next,
    /// which then deleted the new notifications too (seen in testing: all 64 were added, then wiped a few seconds later).
    /// A marker notification tells us when the removal has gone through. Runs on the work queue, never the main thread.
    private func removeAllPendingNotificationsAndWait() {
        let markerID = "ClearingMarker"
        let marker = UNMutableNotificationContent()
        marker.title = "Clearing"
        let markerTrigger = UNTimeIntervalNotificationTrigger(timeInterval: 60 * 60 * 24 * 365, repeats: false)
        let added = DispatchSemaphore(value: 0)
        notificationCenter.add(UNNotificationRequest(identifier: markerID, content: marker, trigger: markerTrigger)) { _ in added.signal() }
        _ = added.wait(timeout: .now() + 5)
        waitUntil { pendingNotificationIdentifiers().contains(markerID) }
        removedNotifications = pendingNotificationIdentifiers()

        notificationCenter.removeAllPendingNotificationRequests()//always start from scratch...
        waitUntil { !pendingNotificationIdentifiers().contains(markerID) }
    }

    /// The text of each notification that is showing, by its identifier.
    private func deliveredNotificationBodies() -> [String: String] {
        let done = DispatchSemaphore(value: 0)
        var bodies: [String: String] = [:]
        notificationCenter.getDeliveredNotifications { notifications in
            bodies = Dictionary(notifications.map { ($0.request.identifier, $0.request.content.body) }, uniquingKeysWith: { first, _ in first })
            done.signal()
        }
        _ = done.wait(timeout: .now() + 5)
        return bodies
    }

    private func pendingNotificationIdentifiers() -> Set<String> {
        let done = DispatchSemaphore(value: 0)
        var identifiers = Set<String>()
        notificationCenter.getPendingNotificationRequests { requests in
            identifiers = Set(requests.map { $0.identifier })
            done.signal()
        }
        _ = done.wait(timeout: .now() + 5)
        return identifiers
    }

    /// Checks the condition every 0.1 seconds, for up to 10 seconds.
    private func waitUntil(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !condition() && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    func scheduleSunriseNotifications() {
        amountOfNotificationsSet = 0
        removeAllPendingNotificationsAndWait()
        registerNotificationCategories()
        // Always start from today. The calendars are reused between runs and the previous run left them weeks ahead,
        // which skipped the first two weeks (e.g. all of Chanukah) whenever notifications were set more than once.
        zmanimCalendar.workingDate = Date()
        jewishCalendar.workingDate = zmanimCalendar.workingDate

        if zmanimCalendar.getSunriseBasedOnElevationSetting()?.timeIntervalSince1970 ?? Date().timeIntervalSince1970 < Date().timeIntervalSince1970 {// if after sunrise, skip today
            addOneDayToCalendars()
        }

        for _ in 1...14 {
            scheduleDailyNotification()
            addOneDayToCalendars()
        }
        zmanimCalendar.workingDate = Date()
        jewishCalendar.workingDate = zmanimCalendar.workingDate//reset to today

        //Tekufa can happen whenever, so not neccesarily sunrise, but in my android app I check for tekufa at sunrise so it makes sense to put this code here
        let tekufaSetting = defaults.integer(forKey: "tekufaOpinion")
        let hebrewDateFormatter = HebrewDateFormatter()
        if (tekufaSetting == 0 && !defaults.bool(forKey: "LuachAmudeiHoraah")) || tekufaSetting == 1  {
            let tekufaContent = UNMutableNotificationContent()
            tekufaContent.title = "Tekufa / Season Changes".localized()
            tekufaContent.sound = .default

            let dateFormatter = DateFormatter()
            if Locale.isHebrewLocale() {
                dateFormatter.dateFormat = "H:mm"
            } else {
                dateFormatter.dateFormat = "h:mm aa"
            }
            dateFormatter.timeZone = timezone // show the tekufa in the location's time zone, like the zmanim notifications
            let backup = jewishCalendar.workingDate
            while jewishCalendar.getTekufaAsDate() == nil {
                jewishCalendar.forward()
            }
            let tekufa = jewishCalendar.getTekufaAsDate()
            let beginTime = Date(timeIntervalSince1970: tekufa!.timeIntervalSince1970 - 1800) // half hour before earlier time
            let endTime = Date(timeIntervalSince1970: tekufa!.timeIntervalSince1970 + 1800) // half hour after later time
            tekufaContent.body = "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: tekufa!) + " " + timeZoneName(at: tekufa!) + ". Do not drink water from ".localized() + dateFormatter.string(from: beginTime) + " until ".localized() + dateFormatter.string(from: endTime)
            jewishCalendar.workingDate = backup
            
            let tekufaTrigger = trigger(at: tekufa?.addingTimeInterval(-1800) ?? Date())
            
            let tekufaRequest = UNNotificationRequest(identifier: "TekufaNotification", content: tekufaContent, trigger: tekufaTrigger)
            notificationCenter.add(tekufaRequest)
            amountOfNotificationsSet+=1
        } else if tekufaSetting == 2 || (tekufaSetting == 0 && defaults.bool(forKey: "LuachAmudeiHoraah")) {
            let tekufaContent = UNMutableNotificationContent()
            tekufaContent.title = "Tekufa / Season Changes".localized()
            tekufaContent.sound = .default
            
            let dateFormatter = DateFormatter()
            if Locale.isHebrewLocale() {
                dateFormatter.dateFormat = "H:mm"
            } else {
                dateFormatter.dateFormat = "h:mm aa"
            }
            dateFormatter.timeZone = timezone // show the tekufa in the location's time zone, like the zmanim notifications
            let backup = jewishCalendar.workingDate
            while jewishCalendar.getTekufaAsDate(shouldMinus21Minutes: true) == nil {
                jewishCalendar.forward()
            }
            let tekufa = jewishCalendar.getTekufaAsDate(shouldMinus21Minutes: true)
            let beginTime = Date(timeIntervalSince1970: tekufa!.timeIntervalSince1970 - 1800) // half hour before earlier time
            let endTime = Date(timeIntervalSince1970: tekufa!.timeIntervalSince1970 + 1800) // half hour after later time
            tekufaContent.body = "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: tekufa!) + " " + timeZoneName(at: tekufa!) + ". Do not drink water from ".localized() + dateFormatter.string(from: beginTime) + " until ".localized() + dateFormatter.string(from: endTime)
            jewishCalendar.workingDate = backup
            
            let tekufaTrigger = trigger(at: tekufa?.addingTimeInterval(-1800) ?? Date())
            
            let tekufaRequest = UNNotificationRequest(identifier: "TekufaNotification", content: tekufaContent, trigger: tekufaTrigger)
            notificationCenter.add(tekufaRequest)
            amountOfNotificationsSet+=1
        } else {
            let tekufaContent = UNMutableNotificationContent()
            tekufaContent.title = "Tekufa / Season Changes".localized()
            tekufaContent.sound = .default
            
            let dateFormatter = DateFormatter()
            if Locale.isHebrewLocale() {
                dateFormatter.dateFormat = "H:mm"
            } else {
                dateFormatter.dateFormat = "h:mm aa"
            }
            dateFormatter.timeZone = timezone // show the tekufa in the location's time zone, like the zmanim notifications
            let backup = jewishCalendar.workingDate
            while jewishCalendar.getTekufaAsDate() == nil {
                jewishCalendar.forward()
            }
            let tekufa = jewishCalendar.getTekufaAsDate()
            let AHTekufa = Date(timeIntervalSince1970: tekufa!.timeIntervalSince1970 - 1260) // 21 minutes in seconds
            let beginTime = Date(timeIntervalSince1970: AHTekufa.timeIntervalSince1970 - 1800) // half hour before earlier time
            let endTime = Date(timeIntervalSince1970: tekufa!.timeIntervalSince1970 + 1800) // half hour after later time
            tekufaContent.body = "Tekufa ".localized() + hebrewDateFormatter.formatTekufaName(jewishCalendar: jewishCalendar).replace("Tekufas ", "").replace("תקופת ", "").localized() + " is today at ".localized() + dateFormatter.string(from: AHTekufa) + "/" + dateFormatter.string(from: tekufa!) + " " + timeZoneName(at: tekufa!) + ". Do not drink water from ".localized() + dateFormatter.string(from: beginTime) + " until ".localized() + dateFormatter.string(from: endTime)
            jewishCalendar.workingDate = backup
            
            let tekufaTrigger = trigger(at: AHTekufa.addingTimeInterval(-1800))
            
            let tekufaRequest = UNNotificationRequest(identifier: "TekufaNotification", content: tekufaContent, trigger: tekufaTrigger)
            notificationCenter.add(tekufaRequest)
            amountOfNotificationsSet+=1
        }
    }
    
    /// The words of the count of each day, from the first.
    static let omerCounts = ["הַיּוֹם יוֹם אֶחָד לָעֹמֶר:",
        "הַיּוֹם שְׁנֵי יָמִים לָעֹמֶר:",
        "הַיּוֹם שְׁלֹשָׁה יָמִים לָעֹמֶר:",
        "הַיּוֹם אַרְבָּעָה יָמִים לָעֹמֶר:",
        "הַיּוֹם חֲמִשָּׁה יָמִים לָעֹמֶר:",
        "הַיּוֹם שִׁשָּׁה יָמִים לָעֹמֶר:",
        "הַיּוֹם שִׁבְעָה יָמִים לָעֹמֶר, שֶׁהֵם שָׁבוּעַ אֶחָד:",
        "הַיּוֹם שְׁמוֹנָה יָמִים לָעֹמֶר, שֶׁהֵם שָׁבוּעַ אֶחָד וְיוֹם אֶחָד:",
        "הַיּוֹם תִּשְׁעָה יָמִים לָעֹמֶר, שֶׁהֵם שָׁבוּעַ אֶחָד וּשְׁנֵי יָמִים:",
        "הַיּוֹם עֲשָׂרָה יָמִים לָעֹמֶר, שֶׁהֵם שָׁבוּעַ אֶחָד וּשְׁלֹשָׁה יָמִים:",
        "הַיּוֹם אַחַד עָשָׂר יוֹם לָעֹמֶר, שֶׁהֵם שָׁבוּעַ אֶחָד וְאַרְבָּעָה יָמִים:",
        "הַיּוֹם שְׁנֵים עָשָׂר יוֹם לָעֹמֶר, שֶׁהֵם שָׁבוּעַ אֶחָד וַחֲמִשָּׁה יָמִים:",
        "הַיּוֹם שְׁלֹשָׁה עָשָׂר יוֹם לָעֹמֶר, שֶׁהֵם שָׁבוּעַ אֶחָד וְשִׁשָּׁה יָמִים:",
        "הַיּוֹם אַרְבָּעָה עָשָׂר יוֹם לָעֹמֶר, שֶׁהֵם שְׁנֵי שָׁבוּעוֹת:",
        "הַיּוֹם חֲמִשָּׁה עָשָׂר יוֹם לָעֹמֶר, שֶׁהֵם שְׁנֵי שָׁבוּעוֹת ויוֹם אֶחָד:",
        "הַיּוֹם שִׁשָּׁה עָשָׂר יוֹם לָעֹמֶר, שֶׁהֵם שְׁנֵי שָׁבוּעוֹת וּשְׁנֵי יָמִים:",
        "הַיּוֹם שִׁבְעָה עָשָׂר יוֹם לָעֹמֶר, שֶׁהֵם שְׁנֵי שָׁבוּעוֹת וּשְׁלֹשָׁה יָמִים:",
        "הַיּוֹם שְׁמוֹנָה עָשָׂר יוֹם לָעֹמֶר, שֶׁהֵם שְׁנֵי שָׁבוּעוֹת וְאַרְבָּעָה יָמִים:",
        "הַיּוֹם תִּשְׁעָה עָשָׂר יוֹם לָעֹמֶר, שֶׁהֵם שְׁנֵי שָׁבוּעוֹת וַחֲמִשָּׁה יָמִים:",
        "הַיּוֹם עֶשְׂרִים יוֹם לָעֹמֶר, שֶׁהֵם שְׁנֵי שָׁבוּעוֹת וְשִׁשָּׁה יָמִים:",
        "הַיּוֹם אֶחָד וְעֶשְׂרִים יוֹם לָעֹמֶר, שֶׁהֵם שְׁלֹשָׁה שָׁבוּעוֹת:",
        "הַיּוֹם שְׁנַיִם וְעֶשְׂרִים יוֹם לָעֹמֶר, שֶׁהֵם שְׁלֹשָׁה שָׁבוּעוֹת וְיוֹם אֶחָד:",
        "הַיּוֹם שְׁלֹשָׁה וְעֶשְׂרִים יוֹם לָעֹמֶר, שֶׁהֵם שְׁלֹשָׁה שָׁבוּעוֹת וּשְׁנֵי יָמִים:",
        "הַיּוֹם אַרְבָּעָה וְעֶשְׂרִים יוֹם לָעֹמֶר, שֶׁהֵם שְׁלֹשָׁה שָׁבוּעוֹת וּשְׁלֹשָׁה יָמִים:",
        "הַיּוֹם חֲמִשָּׁה וְעֶשְׂרִים יוֹם לָעֹמֶר, שֶׁהֵם שְׁלֹשָׁה שָׁבוּעוֹת וְאַרְבָּעָה יָמִים:",
        "הַיּוֹם שִׁשָּׁה וְעֶשְׂרִים יוֹם לָעֹמֶר, שֶׁהֵם שְׁלֹשָׁה שָׁבוּעוֹת וַחֲמִשָּׁה יָמִים:",
        "הַיּוֹם שִׁבְעָה וְעֶשְׂרִים יוֹם לָעֹמֶר, שֶׁהֵם שְׁלֹשָׁה שָׁבוּעוֹת וְשִׁשָּׁה יָמִים:",
        "הַיּוֹם שְׁמוֹנָה וְעֶשְׂרִים יוֹם לָעֹמֶר, שֶׁהֵם אַרְבָּעָה שָׁבוּעוֹת:",
        "הַיּוֹם תִּשְׁעָה וְעֶשְׂרִים יוֹם לָעֹמֶר, שֶׁהֵם אַרְבָּעָה שָׁבוּעוֹת וְיוֹם אֶחָד:",
        "הַיּוֹם שְׁלֹשִׁים יוֹם לָעֹמֶר, שֶׁהֵם אַרְבָּעָה שָׁבוּעוֹת וּשְׁנֵי יָמִים:",
        "הַיּוֹם אֶחָד וּשְׁלֹשִׁים יוֹם לָעֹמֶר, שֶׁהֵם אַרְבָּעָה שָׁבוּעוֹת וּשְׁלֹשָׁה יָמִים:",
        "הַיּוֹם שְׁנַיִם וּשְׁלֹשִׁים יוֹם לָעֹמֶר, שֶׁהֵם אַרְבָּעָה שָׁבוּעוֹת וְאַרְבָּעָה יָמִים:",
        "הַיּוֹם שְׁלֹשָׁה וּשְׁלֹשִׁים יוֹם לָעֹמֶר, שֶׁהֵם אַרְבָּעָה שָׁבוּעוֹת וַחֲמִשָּׁה יָמִים:",
        "הַיּוֹם אַרְבָּעָה וּשְׁלֹשִׁים יוֹם לָעֹמֶר, שֶׁהֵם אַרְבָּעָה שָׁבוּעוֹת וְשִׁשָּׁה יָמִים:",
        "הַיּוֹם חֲמִשָּׁה וּשְׁלֹשִׁים יוֹם לָעֹמֶר, שֶׁהֵם חֲמִשָּׁה שָׁבוּעוֹת:",
        "הַיּוֹם שִׁשָּׁה וּשְׁלֹשִׁים יוֹם לָעֹמֶר, שֶׁהֵם חֲמִשָּׁה שָׁבוּעוֹת וְיוֹם אֶחָד:",
        "הַיּוֹם שִׁבְעָה וּשְׁלֹשִׁים יוֹם לָעֹמֶר, שֶׁהֵם חֲמִשָּׁה שָׁבוּעוֹת וּשְׁנֵי יָמִים:",
        "הַיּוֹם שְׁמוֹנָה וּשְׁלֹשִׁים יוֹם לָעֹמֶר, שֶׁהֵם חֲמִשָּׁה שָׁבוּעוֹת וּשְׁלֹשָׁה יָמִים:",
        "הַיּוֹם תִּשְׁעָה וּשְׁלֹשִׁים יוֹם לָעֹמֶר, שֶׁהֵם חֲמִשָּׁה שָׁבוּעוֹת וְאַרְבָּעָה יָמִים:",
        "הַיּוֹם אַרְבָּעִים יוֹם לָעֹמֶר, שֶׁהֵם חֲמִשָּׁה שָׁבוּעוֹת וַחֲמִשָּׁה יָמִים:",
        "הַיּוֹם אֶחָד וְאַרְבָּעִים יוֹם לָעֹמֶר, שֶׁהֵם חֲמִשָּׁה שָׁבוּעוֹת וְשִׁשָּׁה יָמִים:",
        "הַיּוֹם שְׁנַיִם וְאַרְבָּעִים יוֹם לָעֹמֶר, שֶׁהֵם שִׁשָּׁה שָׁבוּעוֹת:",
        "הַיּוֹם שְׁלֹשָׁה וְאַרְבָּעִים יוֹם לָעֹמֶר, שֶׁהֵם שִׁשָּׁה שָׁבוּעוֹת וְיוֹם אֶחָד:",
        "הַיּוֹם אַרְבָּעָה וְאַרְבָּעִים יוֹם לָעֹמֶר, שֶׁהֵם שִׁשָּׁה שָׁבוּעוֹת וּשְׁנֵי יָמִים:",
        "הַיּוֹם חֲמִשָּׁה וְאַרְבָּעִים יוֹם לָעֹמֶר, שֶׁהֵם שִׁשָּׁה שָׁבוּעוֹת וּשְׁלֹשָׁה יָמִים:",
        "הַיּוֹם שִׁשָּׁה וְאַרְבָּעִים יוֹם לָעֹמֶר, שֶׁהֵם שִׁשָּׁה שָׁבוּעוֹת וְאַרְבָּעָה יָמִים:",
        "הַיּוֹם שִׁבְעָה וְאַרְבָּעִים יוֹם לָעֹמֶר, שֶׁהֵם שִׁשָּׁה שָׁבוּעוֹת וַחֲמִשָּׁה יָמִים:",
        "הַיּוֹם שְׁמוֹנָה וְאַרְבָּעִים יוֹם לָעֹמֶר, שֶׁהֵם שִׁשָּׁה שָׁבוּעוֹת וְשִׁשָּׁה יָמִים:",
        "הַיּוֹם תִּשְׁעָה וְאַרְבָּעִים יוֹם לָעֹמֶר, שֶׁהֵם שִׁבְעָה שָׁבוּעוֹת:"]

    fileprivate func scheduleOmerNotifications() {
        let tomorrow = jewishCalendar.tomorrow() // the count said tonight, including the first night (15 Nissan)
        let dayOfOmer = tomorrow.getDayOfOmer()
        if dayOfOmer != -1 {
            let night = OmerCount.Night(year: tomorrow.getJewishYear(), day: dayOfOmer)
            let content = OmerCount.notificationContent(for: night)
            if lastOmerNotification {
                content.body.append(" / This is the last omer notification until you open the app".localized())
            }

            //same issue as described in scheduleDailyNotifications()
            let notificationTrigger = trigger(at: zmanimCalendar.getTzeitHacochavim(defaults: defaults) ?? zmanimCalendar.getSunsetBasedOnElevationSetting() ?? zmanimCalendar.getSolarMidnight() ?? Date()) // in white nights there may be no tzeit or sunset: fall back to sunset, then solar midnight

            let request = UNNotificationRequest(identifier: night.notificationIdentifier, content: content, trigger: notificationTrigger)
            notificationCenter.add(request)
            amountOfNotificationsSet+=1
        }
    }

    fileprivate func addOneDayToCalendars() {
        addDaysToCalendars(1)
    }

    /// Moves both calendars by whole days in the location's time zone. Adding 86400 seconds skipped or repeated a day across a daylight saving change.
    fileprivate func addDaysToCalendars(_ days: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        zmanimCalendar.workingDate = calendar.date(byAdding: .day, value: days, to: zmanimCalendar.workingDate) ?? zmanimCalendar.workingDate.advanced(by: 86400 * Double(days))
        jewishCalendar.workingDate = zmanimCalendar.workingDate
    }

    func scheduleSunsetNotifications() {
        if defaults.bool(forKey: "omerNotifications") {
            for _ in 1...13 {
                scheduleOmerNotifications()
                addOneDayToCalendars()
            }
            lastOmerNotification = true
            scheduleOmerNotifications()
            lastOmerNotification = false // clean up for next run
            if let later = OmerCount.laterRequest() {
                notificationCenter.add(later)
                amountOfNotificationsSet += 1
            }
        }
        scheduleBirkatHalevanaNotifications()
        
        zmanimCalendar.workingDate = Date()
        jewishCalendar.workingDate = zmanimCalendar.workingDate//reset to today

        while !TefilaRules().isVeseinTalUmatarStartDate(jewishCalendar: jewishCalendar) {
            jewishCalendar.forward()
        }//now that the jewish date is set to the date where we change to Barech Aleinu in the morning, make a notification for sunset the day before
        jewishCalendar.back()
        zmanimCalendar.workingDate = jewishCalendar.workingDate
        let contentBarech = UNMutableNotificationContent()
        contentBarech.title = "Barech Aleinu Tonight!".localized()
        contentBarech.sound = .default
        contentBarech.subtitle = locationName
        contentBarech.body = "Tonight we start saying Barech Aleinu!".localized()

        let triggerBarech = trigger(at: zmanimCalendar.getSunsetBasedOnElevationSetting() ?? zmanimCalendar.getSunTransit() ?? Date()) // no sunset during polar night: use solar noon

        let request = UNNotificationRequest(identifier: "BarechAleinuNotification", content: contentBarech, trigger: triggerBarech)
        notificationCenter.add(request)
        amountOfNotificationsSet+=1
        zmanimCalendar.workingDate = Date()
        jewishCalendar.workingDate = zmanimCalendar.workingDate//reset to today
    }
    
    static let birkatHalevanaDoneMonthKey = "birkatHalevanaDoneMonth"
    static let birkatHalevanaSaidAction = "birkatHalevanaSaid"
    static let birkatHalevanaSkipAction = "birkatHalevanaSkip"

    /// Registers every category at once, since setting the categories replaces the ones registered before.
    private func registerNotificationCategories() {
        let omerAction = UNNotificationAction(identifier: "omerAction", title: "See full text".localized(), options: [.foreground])
        let countedAction = UNNotificationAction(identifier: OmerCount.countedAction, title: "I counted".localized(), options: [])
        let laterAction = UNNotificationAction(identifier: OmerCount.laterAction, title: "Remind me in an hour".localized(), options: [])
        let omerCategory = UNNotificationCategory(identifier: "omerCategory", actions: [countedAction, laterAction, omerAction], intentIdentifiers: [], options: [])
        let saidAction = UNNotificationAction(identifier: Self.birkatHalevanaSaidAction, title: "I said it".localized(), options: [])
        let skipAction = UNNotificationAction(identifier: Self.birkatHalevanaSkipAction, title: "No reminder this month".localized(), options: [])
        let halevanaCategory = UNNotificationCategory(identifier: "birkatHalevanaCategory", actions: [saidAction, skipAction], intentIdentifiers: [], options: [])
        notificationCenter.setNotificationCategories([omerCategory, halevanaCategory])
    }

    /// Like Android: a reminder at Tzeit on each night of the next 30 days that Birkat Halevana can be said,
    /// until the user answers "I said it" or "No reminder this month" for that month. Not on Shabbat or Yom Tov nights, when it isn't said.
    func scheduleBirkatHalevanaNotifications() {
        guard defaults.bool(forKey: "birkat_halevana_notifications") else { return }
        zmanimCalendar.workingDate = Date()
        jewishCalendar.workingDate = zmanimCalendar.workingDate
        for _ in 0..<30 {
            let status = jewishCalendar.getBirchatLevanaStatus()
            let monthKey = "\(jewishCalendar.getJewishYear())-\(jewishCalendar.getJewishMonth())"
            if !status.isEmpty && monthKey != defaults.string(forKey: Self.birkatHalevanaDoneMonthKey) && !jewishCalendar.tomorrow().isAssurBemelacha(),
               let tzeit = zmanimCalendar.getTzeitHacochavim(defaults: defaults), tzeit > Date() {
                let tomorrow = zmanimCalendar.copy()
                tomorrow.workingDate = zmanimCalendar.workingDate.addingTimeInterval(86400)
                let moon = tomorrow.getAlotHashachar(defaults: defaults).map {
                    Self.moonSummary(latitude: lat, longitude: long, timeZone: timezone, start: tzeit, dawn: $0)
                } ?? ""
                let content = UNMutableNotificationContent()
                content.title = "Birkat Halevana tonight".localized()
                content.sound = .default
                content.subtitle = locationName
                content.body = moon.isEmpty ? status : status + "\n" + moon
                content.categoryIdentifier = "birkatHalevanaCategory"
                content.userInfo = ["birkatHalevanaMonth": monthKey]
                let request = UNNotificationRequest(identifier: "BirkatHalevana" + String(Int(tzeit.timeIntervalSince1970)), content: content, trigger: trigger(at: tzeit))
                notificationCenter.add(request)
                amountOfNotificationsSet += 1
            }
            addOneDayToCalendars()
        }
        zmanimCalendar.workingDate = Date()
        jewishCalendar.workingDate = zmanimCalendar.workingDate
    }

    /// Describes the moon between nightfall and dawn: up until moonset, rising later, up all night, or not up.
    /// Returns an empty string if it can't be computed.
    static func moonSummary(latitude: Double, longitude: Double, timeZone: TimeZone, start: Date, dawn: Date) -> String {
        guard dawn > start else { return "" }

        let hebrew = Locale.isHebrewLocale()
        let label = hebrew ? "נראות הירח: " : "Moon Visibility: "

        do {
            let moon = try MoonTimes.compute()
                .on(start)
                .at(latitude, longitude)
                .timezone(timeZone)
                .limit(dawn.timeIntervalSince(start)) // one night only, not a full day
                .execute()

            if moon.alwaysUp {
                return label + (hebrew ? "כל הלילה" : "all night")
            }
            if moon.alwaysDown {
                return label + (hebrew ? "לא נראה הלילה" : "none tonight")
            }

            let formatter = DateFormatter()
            formatter.timeZone = timeZone
            formatter.dateFormat = hebrew ? "H:mm" : "h:mm aa"
            let from = hebrew ? "מ-" : "from "
            let until = hebrew ? "עד " : "until "

            let rise = moon.rise.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970) }
            let set = moon.set.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970) }

            switch (rise, set) {
            case let (rise?, set?):
                return rise < set
                    ? label + from + formatter.string(from: rise) + " " + until + formatter.string(from: set)
                    : label + until + formatter.string(from: set) + ", " + from + formatter.string(from: rise)
            case let (nil, set?):
                return label + until + formatter.string(from: set)  // up at nightfall, sets during the night
            case let (rise?, nil):
                return label + from + formatter.string(from: rise)  // rises during the night, up until dawn
            default:
                return ""
            }
        } catch {
            print(error) // the moon line is a bonus, still show everything else
            return ""
        }
    }
    
    /// Called when the notifications are set (on the work queue). Only the app has something to do then, not the widgets.
    static var onFinish: (() -> Void)?

    // MARK: - Alarms

    /// Whether a zman's reminder rings as an alarm, and on which days of the week (1 is Sunday). No day: once.
    static func alarmKey(_ zman: String) -> String { "Alarm" + zman }
    static func alarmDaysKey(_ zman: String) -> String { "AlarmDays" + zman }
    /// When an alarm that rings once is set for, to turn it off after that.
    static func alarmOnceKey(_ zman: String) -> String { "AlarmOnceAt" + zman }
    /// The alarms that are set, so their reminders don't also come as notifications (the widgets set those too).
    private static let alarmsSetKey = "zmanAlarmsSet"
    private static let daysOfAlarms = 14

    /// Sets exactly these alarms and returns the ones that are set. Only there in the app, on iOS 26 and later.
    static var setAlarms: (([ZmanAlarm]) -> [ZmanAlarm])?

    /// An alarm that rings once is turned off when its time has passed.
    static func turnOffPassedAlarms(defaults: UserDefaults, zmanim: [String]) {
        for zman in zmanim {
            let once = defaults.double(forKey: alarmOnceKey(zman))
            if once > 0 && once <= Date().timeIntervalSince1970 {
                defaults.set(false, forKey: alarmKey(zman))
                defaults.removeObject(forKey: alarmOnceKey(zman))
            }
        }
    }

    /// Sets the alarms of these zmanim and returns the moments they ring, by zman.
    private func scheduleAlarms(for zmanim: [String]) -> [String: [Date]] {
        var saved = defaults.dictionary(forKey: Self.alarmsSetKey) as? [String: [Double]] ?? [:]
        if let setAlarms = Self.setAlarms {
            // one that just rang: not again if the weather has moved its zman a little since
            let now = Date().timeIntervalSince1970
            let rang = saved.mapValues { $0.filter { $0 <= now && $0 > now - 600 } }.filter { !$0.value.isEmpty }
            Self.turnOffPassedAlarms(defaults: defaults, zmanim: zmanim)
            let set = setAlarms(alarms(for: zmanim.filter { defaults.bool(forKey: Self.alarmKey($0)) }).filter { alarm in
                !(rang[alarm.zman] ?? []).contains { abs($0 - alarm.date.timeIntervalSince1970) < 90 }
            })
            for alarm in set where (defaults.array(forKey: Self.alarmDaysKey(alarm.zman)) ?? []).isEmpty {
                defaults.set(alarm.date.timeIntervalSince1970, forKey: Self.alarmOnceKey(alarm.zman))
            }
            saved = Dictionary(grouping: set, by: \.zman).mapValues { $0.map { $0.date.timeIntervalSince1970 } }.merging(rang, uniquingKeysWith: +)
            defaults.set(saved, forKey: Self.alarmsSetKey)
        }
        return saved.mapValues { $0.map { Date(timeIntervalSince1970: $0) } }
    }

    /// The alarms of the next two weeks, or the next one of a zman that doesn't come by then (e.g. on Erev Pesach).
    private func alarms(for zmanim: [String]) -> [ZmanAlarm] {
        guard !zmanim.isEmpty else { return [] }
        let calendar = ROYZmanim.calendar(geoLocation: zmanimCalendar.geoLocation, defaults: defaults)
        let jewishDay = JewishCalendar(workingDate: Date(), timezone: timezone)
        jewishDay.inIsrael = defaults.bool(forKey: "inIsrael")
        jewishDay.useModernHolidays = true
        var civil = Calendar(identifier: .gregorian)
        civil.timeZone = timezone
        let today = calendar.workingDate
        var found: [ZmanAlarm] = []
        var waitingFor = Set(zmanim)
        for day in -1..<maxDaysToLookAhead { // from yesterday: after midnight, chatzot layla may still be ahead
            guard day < Self.daysOfAlarms || !waitingFor.isEmpty, let date = civil.date(byAdding: .day, value: day, to: today) else { break }
            calendar.workingDate = date
            jewishDay.workingDate = date
            for entry in ZmanimFactory.addZmanim(list: [], defaults: defaults, zmanimCalendar: calendar, jewishCalendar: jewishDay) {
                guard zmanim.contains(entry.desc), day < Self.daysOfAlarms || waitingFor.contains(entry.desc), let zman = entry.zman else { continue }
                let rings = zman.addingTimeInterval(TimeInterval(-60 * defaults.integer(forKey: entry.desc)))
                guard rings > Date() else { continue }
                let days = defaults.array(forKey: Self.alarmDaysKey(entry.desc)) as? [Int] ?? []
                guard days.isEmpty ? waitingFor.contains(entry.desc) : days.contains(civil.component(.weekday, from: date)) else { continue }
                waitingFor.remove(entry.desc)
                found.append(ZmanAlarm(zman: entry.desc, date: rings, title: reminderText(entry), stopsByItself: isShabbatOrYomTov(at: rings)))
            }
        }
        return found
    }

    private func reminderText(_ entry: ZmanListEntry) -> String {
        let time = (entry.zman ?? Date()).format(defaults: defaults, timezone: timezone, secondTreatment: entry.secondTreatment)
        return defaults.bool(forKey: "isZmanimInHebrew") ? time + " : " + entry.title : entry.title + " is at " + time
    }

    /// Whether melacha is forbidden at this moment: from candle lighting until the latest time Shabbat or Yom Tov ends.
    private func isShabbatOrYomTov(at date: Date) -> Bool {
        let calendar = ROYZmanim.calendar(geoLocation: zmanimCalendar.geoLocation, defaults: defaults)
        calendar.workingDate = date
        let jewishDay = JewishCalendar(workingDate: date, timezone: timezone)
        jewishDay.inIsrael = defaults.bool(forKey: "inIsrael")
        jewishDay.useModernHolidays = true
        let isForbidden = jewishDay.isAssurBemelacha(), isForbiddenTomorrow = jewishDay.tomorrow().isAssurBemelacha()
        guard isForbidden != isForbiddenTomorrow else { return isForbidden }
        let entries = ZmanimFactory.addZmanim(list: [], defaults: defaults, zmanimCalendar: calendar, jewishCalendar: jewishDay)
        if isForbidden {
            guard let end = entries.filter({ ["Shabbat Ends", "Rabbeinu Tam"].contains($0.desc) }).compactMap(\.zman).max() else { return true }
            return date < end
        }
        guard let start = entries.first(where: { $0.desc == "Candle Lighting" })?.zman ?? calendar.getSunsetBasedOnElevationSetting() else { return true }
        return date >= start
    }

    func scheduleZmanimNotifications() {
        var reminders = defaults.data(forKey: Self.zmanRemindersKey).flatMap { try? JSONDecoder().decode(ZmanReminders.self, from: $0) } ?? ZmanReminders()
        let showing = deliveredNotificationBodies()
        reminders.beginSetting(pending: removedNotifications, delivered: Set(showing.keys), now: Date())
        defer { defaults.set(try? JSONEncoder().encode(reminders), forKey: Self.zmanRemindersKey) }
        if !defaults.bool(forKey: "zmanim_notifications") {
            _ = scheduleAlarms(for: [])
            //if zmanim notifications are off, we can use the other local notifications for daily notifications which are the most important in my opinion
            if zmanimCalendar.getSunriseBasedOnElevationSetting()?.timeIntervalSince1970 ?? Date().timeIntervalSince1970 < Date().timeIntervalSince1970 {// if after sunrise, skip today
                addOneDayToCalendars()
            }
            //we already scheduled for 14 days, so continue from the 15th day
            addDaysToCalendars(14)
            var daysChecked = 0
            while amountOfNotificationsSet < amountOfPossibleNotifications && daysChecked < maxDaysToLookAhead {
                scheduleDailyNotification()
                addOneDayToCalendars()
                daysChecked += 1
            }
            return
        }
        var editableZmanim = ["Alot Hashachar",
                              "Talit And Tefilin",
                              "Sunrise",
                              "Sof Zman Shma MGA",
                              "Sof Zman Shma GRA",
                              "Sof Zman Tefila",
                              "Achilat Chametz",
                              "Biur Chametz",
                              "Chatzot",
                              "Mincha Gedolah",
                              "Mincha Ketana",
                              "Plag HaMincha Halacha Berurah",
                              "Plag HaMincha Yalkut Yosef",
                              "Candle Lighting",
                              "Sunset",
                              "Tzeit Hacochavim",
                              "Tzeit Hacochavim (Stringent)",
                              "Fast Ends",
                              "Shabbat Ends",
                              "Rabbeinu Tam",
                              "Chatzot Layla"]

        for string in editableZmanim {
            if !defaults.bool(forKey: "Notify"+string) || defaults.integer(forKey: string) < 0 {
                editableZmanim.remove(at: editableZmanim.firstIndex(of: string)!)//get rid of zmanim we do not want to notify for
            }
        }
        let alarms = scheduleAlarms(for: editableZmanim)
        if editableZmanim.isEmpty {
            //if there are no zmanim to notify for, we can use the other local notifications for daily notifications which are the most important in my opinion
            if zmanimCalendar.getSunriseBasedOnElevationSetting()?.timeIntervalSince1970 ?? Date().timeIntervalSince1970 < Date().timeIntervalSince1970 {// if after sunrise, skip today
                addOneDayToCalendars()
            }
            //we already scheduled for 14 days, so continue from the 15th day
            addDaysToCalendars(14)
            var daysChecked = 0
            while amountOfNotificationsSet < amountOfPossibleNotifications && daysChecked < maxDaysToLookAhead {
                scheduleDailyNotification()
                addOneDayToCalendars()
                daysChecked += 1
            }
            return
        }
        addDaysToCalendars(-1) // from yesterday: after midnight, its chatzot layla may still be ahead
        var daysChecked = -1
        // Stop after a year even if we did not fill every slot. Some choices can never (or rarely) produce a notification,
        // e.g. only "Shabbat Ends" with notifications on Shabbat turned off, and this loop would otherwise never end.
        while amountOfNotificationsSet <= amountOfPossibleNotifications && daysChecked < maxDaysToLookAhead {
            daysChecked += 1
            var zmanim: Array<ZmanListEntry> = []
            zmanim = ZmanimFactory.addZmanim(list: zmanim, defaults: defaults, zmanimCalendar: zmanimCalendar, jewishCalendar: jewishCalendar)
            for zmanEntry in zmanim {
                let zman = zmanEntry.zman
                let notifyAt = zman?.addingTimeInterval(TimeInterval(-60 * defaults.integer(forKey: zmanEntry.desc)))
                // an alarm takes the notification's place (the weather may have moved the zman a little since it was set)
                let isAlarm = alarms[zmanEntry.desc]?.contains { abs($0.timeIntervalSince(notifyAt ?? .distantPast)) < 300 } ?? false
                if let zman, let notifyAt, !isAlarm {
                    let zmanContent = UNMutableNotificationContent()
                    zmanContent.title = zmanEntry.title
                    zmanContent.sound = .default
                    zmanContent.subtitle = locationName
                    zmanContent.interruptionLevel = .timeSensitive
                    zmanContent.body = reminderText(zmanEntry)
                    if amountOfNotificationsSet == amountOfPossibleNotifications {// if this is the last notification being set
                        zmanContent.body = zmanContent.body.appending(" / Last notification until the app is opened again.".localized())
                    }

                    let notifyOnShabbatYomTov = defaults.bool(forKey: "zmanim_notifications_on_shabbat")
                    let afterShabbatYomTovZman = ["Rabbeinu Tam", "Shabbat Ends", "Chatzot Layla"].contains(zmanEntry.desc)
                    let nightZman = afterShabbatYomTovZman || ["Tzeit Hacochavim", "Tzeit Hacochavim (Stringent)"].contains(zmanEntry.desc)
                    if !notifyOnShabbatYomTov && ((jewishCalendar.isAssurBemelacha() && !afterShabbatYomTovZman) || (nightZman && jewishCalendar.tomorrow().isAssurBemelacha())) {
                        //no notification
                    } else {//notify
                        if amountOfNotificationsSet <= amountOfPossibleNotifications && editableZmanim.contains(zmanEntry.desc) {
                            let now = Date()
                            let action = reminders.action(key: zmanEntry.desc, title: zmanEntry.title, zman: zman, notifyAt: notifyAt, now: now)
                            switch action {
                            case .schedule, .giveNow:
                                let isLate = action == .giveNow
                                let id = UUID().uuidString
                                notificationCenter.add(UNNotificationRequest(identifier: id, content: zmanContent, trigger: isLate ? nil : trigger(at: notifyAt)))
                                reminders.add(.init(id: id, key: zmanEntry.desc, title: zmanEntry.title, zman: zman, notifyAt: isLate ? now : notifyAt))
                                amountOfNotificationsSet+=1
                            case .correct(let id):
                                // the time in the one that is showing, without a sound; not if it was dismissed
                                if let body = showing[id], !body.hasPrefix(zmanContent.body) {
                                    zmanContent.sound = nil
                                    zmanContent.interruptionLevel = .passive
                                    notificationCenter.add(UNNotificationRequest(identifier: id, content: zmanContent, trigger: nil))
                                }
                            case .skip:
                                break
                            }
                        }
                    }
                }
            }
            addOneDayToCalendars()
        }
//        notificationCenter.getNotificationSettings { settings in
//            if settings.authorizationStatus != .authorized {
//                print("Notifications not authorized!")
//            } else if settings.timeSensitiveSetting == .enabled {
//                print("Time Sensitive notifications are enabled.")
//            } else if settings.timeSensitiveSetting == .disabled {
//                print("Time Sensitive notifications are disabled.")
//            } else if settings.timeSensitiveSetting == .notSupported {
//                print("Time Sensitive notifications are not supported.")
//            }
//        }

        //printPendingNotifications()
    }

    // MARK: - Helper methods

    /// Reschedules all notifications. Safe to call from any thread: it returns right away and does the work on a background queue.
    /// The completion is called on the work queue once the notifications are set.
    func initializeLocationObjectsAndSetNotifications(completion: (() -> Void)? = nil, deviceLocation: DeviceLocationSource = .live) {
        requestRun(onlyForElevation: false, deviceLocation: deviceLocation, completion: completion)
    }

    private func requestRun(onlyForElevation: Bool, deviceLocation: DeviceLocationSource, completion: (() -> Void)?) {
        workQueue.async { [self] in
            if let completion {
                completions.append(completion)
            }
            var options = RunOptions(onlyForElevation: onlyForElevation, deviceLocation: deviceLocation)
            if let queued = nextRun {
                options.onlyForElevation = queued.onlyForElevation && onlyForElevation
                if case .live = deviceLocation {
                    options.deviceLocation = queued.deviceLocation // keep a location someone already handed us
                }
            }
            nextRun = options
            if notificationsAreBeingSet || runIsAboutToStart {
                return // the newest settings are picked up by the run that is about to start, or once the current run finishes
            }
            runIsAboutToStart = true
            workQueue.asyncAfter(deadline: .now() + Self.combineRequestsWindow) { [self] in
                runIsAboutToStart = false
                if let options = nextRun, !notificationsAreBeingSet {
                    nextRun = nil
                    startRun(options)
                }
            }
        }
    }

    private func startRun(_ options: RunOptions) {
        notificationsAreBeingSet = true
        if anotherProcessIsSettingNotifications() {
            workQueue.asyncAfter(deadline: .now() + Self.otherProcessRetryDelay) { [self] in
                startRun(options)
            }
            return
        }
        currentRun = options
        claimRun()
        setNotificationsOnWorkQueue()
    }

    private func anotherProcessIsSettingNotifications() -> Bool {
        let startedAt = defaults.double(forKey: Self.runStartedAtKey)
        let runInProgress = startedAt > 0 && Date().timeIntervalSince1970 - startedAt < Self.runTimeout
        return runInProgress && defaults.string(forKey: Self.runOwnerKey) != Self.processRunID
    }

    private func claimRun() {
        defaults.set(Self.processRunID, forKey: Self.runOwnerKey)
        defaults.set(Date().timeIntervalSince1970, forKey: Self.runStartedAtKey)
    }

    /// For the widgets and the background refresh: sets the notifications unless the app, a widget or a background refresh already did
    /// today, so two processes don't clear and add them at the same time.
    /// The day is only marked once a run finishes, so a run that was cut short is tried again.
    func setNotificationsIfNotDoneToday(deviceLocation: DeviceLocationSource = .saved, completion: (() -> Void)? = nil) {
        let startedAt = defaults.double(forKey: Self.runStartedAtKey)
        let runInProgress = startedAt > 0 && Date().timeIntervalSince1970 - startedAt < Self.runTimeout
        if defaults.string(forKey: Self.lastScheduledDayKey) == Self.todayString() || runInProgress {
            completion?()
            return
        }
        claimRun() // claim it before the work queue starts the run
        initializeLocationObjectsAndSetNotifications(completion: completion, deviceLocation: deviceLocation)
    }

    /// Called on the work queue when a run is done.
    private func finishSettingNotifications(scheduled: Bool = true) {
        notificationsAreBeingSet = false
        if defaults.string(forKey: Self.runOwnerKey) == Self.processRunID {
            defaults.removeObject(forKey: Self.runStartedAtKey)
        }
        if scheduled {
            defaults.set(Self.todayString(), forKey: Self.lastScheduledDayKey)
        } else {
            defaults.removeObject(forKey: Self.lastScheduledDayKey) // nothing was set, so let a widget or the background refresh try again today
        }
        if let next = nextRun {
            nextRun = nil
            startRun(next)
            return
        }
        #if canImport(WidgetKit) && os(iOS)
        if scheduled && !Bundle.main.bundlePath.hasSuffix(".appex") {
            WidgetCenter.shared.reloadAllTimelines() // the location or settings may have changed; not from a widget, which would reload itself
        }
        #endif
        if scheduled { Self.onFinish?() }
        let finished = completions
        completions = []
        finished.forEach { $0() }
    }

    private func setNotificationsOnWorkQueue() {
        if defaults.bool(forKey: "useAdvanced") {
            setLocation(defaultsLN: "advancedLN", defaultsLat: "advancedLat", defaultsLong: "advancedLong", defaultsTimezone: "advancedTimezone")
        } else if defaults.bool(forKey: "useLocation1") {
            setLocation(defaultsLN: "location1", defaultsLat: "location1Lat", defaultsLong: "location1Long", defaultsTimezone: "location1Timezone")
        } else if defaults.bool(forKey: "useLocation2") {
            setLocation(defaultsLN: "location2", defaultsLat: "location2Lat", defaultsLong: "location2Long", defaultsTimezone: "location2Timezone")
        } else if defaults.bool(forKey: "useLocation3") {
            setLocation(defaultsLN: "location3", defaultsLat: "location3Lat", defaultsLong: "location3Long", defaultsTimezone: "location3Timezone")
        } else if defaults.bool(forKey: "useLocation4") {
            setLocation(defaultsLN: "location4", defaultsLat: "location4Lat", defaultsLong: "location4Long", defaultsTimezone: "location4Timezone")
        } else if defaults.bool(forKey: "useLocation5") {
            setLocation(defaultsLN: "location5", defaultsLat: "location5Lat", defaultsLong: "location5Long", defaultsTimezone: "location5Timezone")
        } else if defaults.bool(forKey: "useZipcode") {
            setLocation(defaultsLN: "locationName", defaultsLat: "lat", defaultsLong: "long", defaultsTimezone: "timezone")
        } else {
            switch currentRun.deviceLocation {
            case .given(let location):
                scheduleForDeviceLocation(location)
            case .saved where Self.lastDeviceLocation() != nil:
                scheduleForSavedDeviceLocation()
            case .live, .saved:
                // LocationManager answers every caller (the main screen and notifications can ask at the same time) on the main thread,
                // so the callbacks hop back to the work queue for the actual scheduling.
                LocationManager.shared.getUserLocation { location in
                    self.workQueue.async { [self] in
                        guard let location else {
                            // No live location: fall back to the last one the main screen found, so notifications still get rescheduled.
                            scheduleForSavedDeviceLocation()
                            return
                        }
                        scheduleForDeviceLocation(location)
                    }
                }
            }
            return // prevent the code at the bottom from running since it will happen in the above mmethod's callback
        }
        if waitingForElevation {
            return
        }
        // the weather-accurate calendar (ROYZmanim): the data the app loaded (in memory or stored), no network
        zmanimCalendar = ROYZmanim.calendar(geoLocation: GeoLocation(locationName: locationName, latitude: lat, longitude: long, elevation: elevation, timeZone: timezone), defaults: defaults)
        refreshWidgetTimes()
        scheduleSunriseNotifications()// always call this first as it removes all previously set notifications
        scheduleSunsetNotifications()
        scheduleZmanimNotifications()
        finishSettingNotifications()
    }
        
    /// Keys for the last device location the main screen found. Used when notifications cannot get a live location.
    static let lastDeviceLatKey = "lastDeviceLat"
    static let lastDeviceLongKey = "lastDeviceLong"
    static let lastDeviceNameKey = "lastDeviceLocationName"
    static let lastDeviceTimezoneKey = "lastDeviceTimezone"

    /// Saves the device location so notifications can still be scheduled later if a live location is not available.
    static func saveLastDeviceLocation(latitude: Double, longitude: Double, timeZone: TimeZone, name: String) {
        let defaults = UserDefaults.getMyUserDefaults()
        defaults.set(latitude, forKey: lastDeviceLatKey)
        defaults.set(longitude, forKey: lastDeviceLongKey)
        defaults.set(timeZone.identifier, forKey: lastDeviceTimezoneKey)
        defaults.set(name, forKey: lastDeviceNameKey)
    }

    static func lastDeviceLocation() -> (latitude: Double, longitude: Double, timeZone: TimeZone, name: String)? {
        let defaults = UserDefaults.getMyUserDefaults()
        guard defaults.object(forKey: lastDeviceLatKey) != nil, defaults.object(forKey: lastDeviceLongKey) != nil else {
            return nil
        }
        let timeZone = TimeZone(identifier: defaults.string(forKey: lastDeviceTimezoneKey) ?? "") ?? TimeZone.current
        return (defaults.double(forKey: lastDeviceLatKey), defaults.double(forKey: lastDeviceLongKey), timeZone, defaults.string(forKey: lastDeviceNameKey) ?? "")
    }

    /// The saved device location's name, if it is within 5 km of this location (still the same place). Used when looking up the name fails.
    static func savedDeviceLocationName(near location: CLLocation) -> String? {
        guard let saved = lastDeviceLocation(), !saved.name.isEmpty else { return nil }
        let savedLocation = CLLocation(latitude: saved.latitude, longitude: saved.longitude)
        return savedLocation.distance(from: location) < 5000 ? saved.name : nil
    }

    /// Runs on the work queue: names a device location the same way the main screen does (for the saved elevation) and schedules for it.
    private func scheduleForDeviceLocation(_ location: CLLocation) {
        LocationManager.shared.resolveLocationName(with: location) { fullName in
            LocationManager.shared.resolveShortLocationName(with: location) { shortName in
                self.workQueue.async { [self] in
                    // If the name lookup failed, reuse the saved name when we are still in the same place.
                    let elevationName = fullName ?? Self.savedDeviceLocationName(near: location) ?? ""
                    Self.saveLastDeviceLocation(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, timeZone: TimeZone.current, name: elevationName)
                    deviceLocationShortName = (elevationName, shortName ?? elevationName)
                    scheduleForCurrentLocation(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, timeZone: TimeZone.current,
                                               locationName: shortName ?? elevationName, elevationName: elevationName)
                }
            }
        }
    }

    /// Runs on the work queue: schedules for the last device location the app found, or gives up until the app opens if there is none.
    private func scheduleForSavedDeviceLocation() {
        guard let saved = Self.lastDeviceLocation() else {
            print("Could not get the location for notifications and none is saved. Skipping until the app opens again")
            finishSettingNotifications(scheduled: false)
            return
        }
        let locationName = currentRun.onlyForElevation && deviceLocationShortName?.fullName == saved.name ? deviceLocationShortName?.shortName ?? saved.name : saved.name
        scheduleForCurrentLocation(latitude: saved.latitude, longitude: saved.longitude, timeZone: saved.timeZone, locationName: locationName, elevationName: saved.name)
    }

    /// Runs on the work queue: sets up the calendars for the device location and schedules everything.
    /// The elevation is looked up by elevationName, the name the main screen saves it under; locationName is shown in the notifications.
    private func scheduleForCurrentLocation(latitude: Double, longitude: Double, timeZone: TimeZone, locationName: String, elevationName: String) {
        lat = latitude
        long = longitude
        timezone = timeZone.corrected()
        self.locationName = elevationName
        resolveElevation()
        if waitingForElevation {
            return
        }
        if !locationName.isEmpty {
            self.locationName = locationName
        }
        // the weather-accurate calendar (ROYZmanim): the data the app loaded (in memory or stored), no network
        zmanimCalendar = ROYZmanim.calendar(geoLocation: GeoLocation(locationName: self.locationName, latitude: lat, longitude: long, elevation: elevation, timeZone: timezone), defaults: defaults)
        refreshWidgetTimes()
        jewishCalendar = JewishCalendar(workingDate: Date(), timezone: timezone)
        jewishCalendar.inIsrael = defaults.bool(forKey: "inIsrael")
        jewishCalendar.useModernHolidays = true
        scheduleSunriseNotifications() // always call this first as it removes all previously set notifications
        scheduleSunsetNotifications()
        scheduleZmanimNotifications()
        finishSettingNotifications()
    }

    /// The widgets' times follow whatever the notifications are set again for: another place, elevation or day.
    private func refreshWidgetTimes() {
        #if os(iOS)
        WidgetZmanimSync.refresh(geoLocation: zmanimCalendar.geoLocation, defaults: defaults)
        #endif
    }

    func setLocation(defaultsLN:String, defaultsLat:String, defaultsLong:String, defaultsTimezone:String) {
        locationName = defaults.string(forKey: defaultsLN) ?? ""
        lat = defaults.double(forKey: defaultsLat)
        long = defaults.double(forKey: defaultsLong)
        resolveElevation()
        timezone = (TimeZone.init(identifier: defaults.string(forKey: defaultsTimezone) ?? TimeZone.current.identifier) ?? TimeZone.current).corrected()
        jewishCalendar = JewishCalendar(workingDate: Date(), timezone: timezone)
        jewishCalendar.inIsrael = defaults.bool(forKey: "inIsrael")
        jewishCalendar.useModernHolidays = true
    }
    
    func resolveElevation() {
        // Name the place before looking anything up, so the elevation is read and saved under the same key.
        let hadNoName = locationName.isEmpty
        if hadNoName {
            locationName = "Lat: " + String(lat) + " Long: " + String(long)
            if defaults.bool(forKey: "setElevationToLastKnownLocation") {
                self.elevation = self.defaults.double(forKey: "elevation" + (defaults.string(forKey: "lastKnownLocation") ?? ""))
                return
            }
        }
        let elevationKey = "elevation" + self.locationName
        if GroundElevation.hasUsableElevation(defaults, locationName) {//if we have been here before, use the elevation saved for this location
            if self.defaults.bool(forKey: "useElevation") {
                self.elevation = self.defaults.double(forKey: elevationKey)
                // an AWS stand-in: asked of the server again in the background
                GroundElevation.refreshTemporary(defaults, name: locationName, latitude: lat, longitude: long)
            } else {
                self.elevation = 0
            }
        } else {//never set, or stored before it came from the refraction server: get the elevation from online
            if self.defaults.bool(forKey: "useElevation") {
                self.elevation = 0 // not the previous location's elevation; the notifications are set once the lookup finishes
                if !currentRun.onlyForElevation {
                    waitingForElevation = true
                    getElevationFromOnline(saveAs: elevationKey) { [self] in
                        waitingForElevation = false
                        startRun(RunOptions(onlyForElevation: true, deviceLocation: .saved))
                    }
                }
            } else {
                self.elevation = 0//undo any previous values
            }
        }
    }
 

    func getShabbatAndOrChag() -> String {
        let hebrew = defaults.bool(forKey: "isZmanimInHebrew")
        
        if jewishCalendar.isYomTovAssurBemelacha() && jewishCalendar.getDayOfWeek() == 7 {
            return hebrew ? "שבת/חג" : "Shabbat/Ḥag";
        } else if jewishCalendar.getDayOfWeek() == 7 {
            return hebrew ? "שבת" : "Shabbat";
        } else {
            let americanized = defaults.bool(forKey: "isZmanimAmericanized")
            return hebrew ? "חג" :
            americanized ? "Chag" : "Ḥag";
        }
    }
    
    /// Looks the elevation up and saves it for the location (GroundElevation), then calls completion on the work queue, also when
    /// the lookup failed (nothing is saved then, so the next time tries again instead of storing 0 forever). The run that
    /// continues with it (from the saved device location, without another GPS fix) never looks up again, so a lookup can't repeat forever.
    func getElevationFromOnline(saveAs elevationKey: String, completion: @escaping () -> Void) {
        GroundElevation.lookUpAndStore(defaults, name: locationName, latitude: lat, longitude: long, queue: workQueue) { _ in
            completion()
        }
    }
    
    func printPendingNotifications() {
        UNUserNotificationCenter.current().getPendingNotificationRequests { requests in
            print("🚀 Pending Notifications: \(requests.count)")
            for request in requests {
                //print("🔔 Identifier: \(request.identifier)")
                print("📅 Trigger: \(String(describing: request.trigger))")
                print("📝 Content: \(request.content.body)")
            }
        }
    }

}

// MARK: - "I counted"

/// The night whose count was marked as said, on its reminder or in the Omer widget, and "Remind me in an hour".
/// Only what the user pressed: nothing is known of a night that isn't marked (on Shabbat it can't be).
enum OmerCount {
    struct Night: Equatable {
        /// The Jewish year
        let year: Int
        let day: Int

        var key: String { "\(year)-\(day)" }
        var notificationIdentifier: String { "Omer" + key }

        init(year: Int, day: Int) {
            self.year = year
            self.day = day
        }

        init?(key: String) {
            let parts = key.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 2, (1...49).contains(parts[1]) else { return nil }
            self.init(year: parts[0], day: parts[1])
        }
    }

    static let countedAction = "omerCounted"
    static let laterAction = "omerLater"
    static let nightKey = "omerNight"
    private static let countedKey = "omerCountedNight"
    private static let laterNightKey = "omerLaterNight"
    private static let laterTimeKey = "omerLaterTime"
    private static let laterIdentifier = "OmerLater"
    private static var defaults: UserDefaults { UserDefaults.getMyUserDefaults() }

    static func isCounted(_ night: Night) -> Bool {
        defaults.string(forKey: countedKey) == night.key
    }

    /// Marks it, and takes away what still reminds of it.
    static func markCounted(_ night: Night) {
        // an old reminder that is only answered now doesn't undo a later night's mark
        let last = defaults.string(forKey: countedKey).flatMap(Night.init(key:))
        if last.map({ ($0.year, $0.day) < (night.year, night.day) }) ?? true {
            defaults.set(night.key, forKey: countedKey)
        }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [night.notificationIdentifier, laterIdentifier])
        center.removePendingNotificationRequests(withIdentifiers: [laterIdentifier])
    }

    static func remindLater(of night: Night) async {
        defaults.set(night.key, forKey: laterNightKey)
        defaults.set(Date().addingTimeInterval(60 * 60).timeIntervalSince1970, forKey: laterTimeKey)
        guard let request = laterRequest() else { return }
        try? await UNUserNotificationCenter.current().add(request)
    }

    /// The reminder that was asked for, if its time is still to come. Setting the notifications removes them all, so it's added again then.
    static func laterRequest() -> UNNotificationRequest? {
        let interval = defaults.double(forKey: laterTimeKey) - Date().timeIntervalSince1970
        guard interval > 0, let night = defaults.string(forKey: laterNightKey).flatMap(Night.init(key:)), !isCounted(night) else { return nil }
        return UNNotificationRequest(identifier: laterIdentifier, content: notificationContent(for: night),
                                     trigger: UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false))
    }

    static func notificationContent(for night: Night) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "Day of Omer".localized()
        content.sound = .default
        content.subtitle = "Don't forget to count!".localized()
        content.body = NotificationManager.omerCounts[night.day - 1]
        content.categoryIdentifier = "omerCategory"
        content.userInfo = ["omerAction": "showView", "omerDay": night.day, nightKey: night.key]
        return content
    }
}
