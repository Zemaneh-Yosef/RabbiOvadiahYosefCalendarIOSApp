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
    static var geoLocation = GeoLocation()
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
