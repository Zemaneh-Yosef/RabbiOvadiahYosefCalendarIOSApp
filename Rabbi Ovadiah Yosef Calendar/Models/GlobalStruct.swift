//
//  GlobalStruct.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by Elyahu Jacobi on 5/22/25.
//

import KosherSwift
import Foundation

struct GlobalStruct {
    static var useElevation = false
    /// Greenwich until a place is known (see `hasPlace`).
    static var geoLocation = GeoLocation() {
        didSet {
            hasPlace = geoLocation.latitude != 0 || geoLocation.longitude != 0
            if geoLocation.latitude != oldValue.latitude || geoLocation.longitude != oldValue.longitude || geoLocation.timeZone != oldValue.timeZone {
                NotificationCenter.default.post(name: placeDidChange, object: nil)
            }
        }
    }
    /// Whether `geoLocation` is a real place, so times such as sunset can be relied on.
    private(set) static var hasPlace = false
    /// Posted when `geoLocation` becomes another place, on the thread that set it (the main thread).
    static let placeDidChange = Notification.Name("GlobalStruct.placeDidChange")
    static var jewishCalendar = JewishCalendar()
    static var chosenPrayer = ""
    static var meEyinShaloshChoices = ""
    static var siyumChoices = Array<String>()
    static var userChosenDate = Date()
    static var lastTimeUserWasInApp = Date()
    static var tehilimToScrollTo = 1

    static func resetChosenDateIfUserWasAway() -> Bool {
        let now = Date()
        let wasAway = !Calendar.current.isDate(lastTimeUserWasInApp, inSameDayAs: now) || now.timeIntervalSince(lastTimeUserWasInApp) > 2 * 60 * 60
        lastTimeUserWasInApp = now
        if wasAway {
            userChosenDate = now
            jewishCalendar.workingDate = now
        }
        return wasAway
    }
}
