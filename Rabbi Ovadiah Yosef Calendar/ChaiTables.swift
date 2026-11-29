//
//  ChaiTables.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by Elyahu Jacobi on 8/9/23.
//

import Foundation
import KosherSwift

class ChaiTables {
    
    var chaitableVisibleSunrise: String
    var jewishCalendar = JewishCalendar()
    var useVisibleSunrise: Bool = true
    
    init(locationName: String, jewishCalendar: JewishCalendar, defaults: UserDefaults) {
        chaitableVisibleSunrise = defaults.string(forKey: "visibleSunriseTable\(locationName)\(jewishCalendar.getJewishYear())") ?? ""
        self.jewishCalendar = jewishCalendar
        if defaults.object(forKey: "useMishorSunrise".appending(locationName)) != nil {
            useVisibleSunrise = defaults.bool(forKey: "useMishorSunrise".appending(locationName))
        }
    }
    
    func getVisibleSurise(forDate: Date) -> Date? {
        if !useVisibleSunrise {
            return nil
        }
        var hebrewCal = Calendar(identifier: .hebrew)
        hebrewCal.timeZone = jewishCalendar.timeZone
        
        let components = hebrewCal.dateComponents([.month, .day], from: forDate)
            
        var month = components.month ?? 0
        if !jewishCalendar.isJewishLeapYear() && month >= 7 {
            month = month - 1
        }
        let day = components.day ?? 0
        
        let rows = chaitableVisibleSunrise.components(separatedBy: "\n")
        var parsedTable: [[String]] = []

        for row in rows {
            let columns = row.components(separatedBy: ",")
            parsedTable.append(columns)
        }
        
        guard parsedTable.indices.contains(day + 1), parsedTable[day + 1].indices.contains(month) else {
            return nil
        }
        
        let visibleSunrise = parsedTable[day + 1][month]
        
        let dateFormatter = DateFormatter()
        dateFormatter.timeZone = jewishCalendar.timeZone
        dateFormatter.dateFormat = "HH:mm:ss"

        guard let currentTime = dateFormatter.date(from: visibleSunrise) else {
            return nil // Unable to parse the time string
        }

        // Read the table's time and combine it with the date in the location's time zone, not the phone's.
        // Otherwise the result is off by the time difference when the phone is in another time zone (e.g. while traveling).
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = jewishCalendar.timeZone
        let currentDate = forDate

        let timeComponents = calendar.dateComponents([.hour, .minute, .second], from: currentTime)
        let dateComponents = calendar.dateComponents([.year, .month, .day], from: currentDate)

        var combinedComponents = DateComponents()
        combinedComponents.year = dateComponents.year
        combinedComponents.month = dateComponents.month
        combinedComponents.day = dateComponents.day
        combinedComponents.hour = timeComponents.hour
        combinedComponents.minute = timeComponents.minute
        combinedComponents.second = timeComponents.second

        return calendar.date(from: combinedComponents)
    }
}
