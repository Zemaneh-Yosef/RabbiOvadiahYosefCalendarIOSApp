//
//  Extensions.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by Elyahu Jacobi on 12/26/23.
//

import Foundation
import KosherSwift
import ROYZmanimKit
import UIKit

public extension JewishCalendar {
    
    func tomorrow() -> JewishCalendar {
        let result = copy()
        result.forward()
        return result
    }
    
    func yesterday() -> JewishCalendar {
        let result = copy()
        result.back()
        return result
    }
    
    func currentToString(zmanimCalendar: ComprehensiveZmanimCalendar) -> String {
        let jewishCalendar = copy()
        jewishCalendar.workingDate = zmanimCalendar.workingDate
        if (Date() > zmanimCalendar.getSunset() ?? Date()) {
            jewishCalendar.forward()
        }
        let hdf = HebrewDateFormatter().withCorrectEnglishMonths()
        hdf.hebrewFormat = Locale.isHebrewLocale()
        return hdf.format(jewishCalendar: jewishCalendar)
    }
    
    func getSpecialDay(addOmer: Bool) -> String {
        var result = Array<String>()
        let isHebrew = Locale.isHebrewLocale()
                
        let yomTovOfToday = yomTovAsString()
        forward()
        let yomTovOfNextDay = yomTovAsString()
        back()
        
        if yomTovOfToday.isEmpty && yomTovOfNextDay.isEmpty {
            //Do nothing
        } else if yomTovOfToday.isEmpty && !yomTovOfNextDay.hasPrefix("Erev") {
            if isHebrew {
                if !yomTovOfNextDay.hasPrefix("ערב") {
                    result.append("ערב ".appending(yomTovOfNextDay))
                }
            } else {
                result.append("Erev " + yomTovOfNextDay)
            }
        } else if !(yomTovOfNextDay.isEmpty) && !yomTovOfNextDay.hasPrefix("Erev") && !yomTovOfToday.hasSuffix(yomTovOfNextDay) {
            if isHebrew {
                if !yomTovOfNextDay.hasPrefix("ערב") {
                    result.append(yomTovOfToday.appending(" / ערב ").appending(yomTovOfNextDay))
                } else {
                    result.append(yomTovOfToday)
                }
            } else {
                result.append(yomTovOfToday + " / Erev " + yomTovOfNextDay)
            }
        } else {
            if (yomTovOfToday == "Chol Hamoed Pesach" || yomTovOfToday == "חול המועד פסח") && yomTovOfNextDay != yomTovOfToday {
                result.append(yomTovOfToday.appending(isHebrew ? " / ערב " : " / Erev ").appending(yomTovOfNextDay))
            } else {
                if !yomTovOfToday.isEmpty {
                    result.append(yomTovOfToday)
                }
            }
        }
        
        result = addTaanitBechorot(result: result)
        result = addRoshChodesh(result: result)

        if addOmer {
            result = addDayOfOmer(result: result)
        }

        result = replaceChanukahWithDayOfChanukah(result: result)

        return result.joined(separator: " / ")
    }
    
    func addTaanitBechorot(result:Array<String>) -> Array<String> {
        var arr = result
        if tomorrowIsTaanitBechorot() {
            arr.append("Erev Taanit Bechorot".localized())
        }
        if isTaanisBechoros() {
            arr.append("Taanit Bechorot".localized())
        }
        return arr
    }
    
    func tomorrowIsTaanitBechorot() -> Bool {
        forward()
        let result = isTaanisBechoros()
        back()
        return result
    }
    
    func addRoshChodesh(result:Array<String>) -> Array<String> {
        var arr = result
        let roshChodeshOrErevRoshChodesh = getRoshChodeshOrErevRoshChodesh()
        if !roshChodeshOrErevRoshChodesh.isEmpty {
            arr.append(roshChodeshOrErevRoshChodesh)
        }
        return arr
    }
    
    func getRoshChodeshOrErevRoshChodesh() -> String {
        var result = ""
        let hebrewDateFormatter = DateFormatter()
        hebrewDateFormatter.calendar = Calendar(identifier: .hebrew)
        hebrewDateFormatter.dateFormat = "MMMM"

        let nextHebrewMonth = hebrewDateFormatter.string(from: workingDate.advanced(by: 86400 * 3))
            .replacingOccurrences(of: "Heshvan", with: "Cheshvan")
            .replacingOccurrences(of: "Tamuz", with: "Tammuz")// advance 3 days into the future, because Rosh Chodesh can be 2 days and we need to know what the next month is at most 3 days before
        
        if isRoshChodesh() {
            result = "Rosh Chodesh ".localized() + nextHebrewMonth
        } else if isErevRoshChodesh() {
            result = "Erev Rosh Chodesh ".localized() + nextHebrewMonth
        }
        
        if (!result.isEmpty && !isErevRoshChodesh()) {// do not show the numbers for Erev Rosh Chodesh or if Rosh Chodesh is one day
            if (yesterday().getJewishDayOfMonth() == 30) {
                result += " (2)";
            } else if (tomorrow().getJewishDayOfMonth() == 1) {
                result += " (1)";
            }
        }
        
        return result
    }
    
    func replaceChanukahWithDayOfChanukah(result:Array<String>) -> Array<String> {
        var arr = result
        let dayOfChanukah = getDayOfChanukah()
        if dayOfChanukah != -1 {
            if let index = arr.firstIndex(of: "Chanukah") {
                arr.remove(at: index)
            }
            if let index = arr.firstIndex(of: "חנוכה") {
                arr.remove(at: index)
            }
            if Locale.isHebrewLocale() {
                let hebrewDateFormatter = HebrewDateFormatter()
                hebrewDateFormatter.hebrewFormat = true
                arr.append(hebrewDateFormatter.formatHebrewNumber(number: dayOfChanukah).appending(" חנוכה"))
            } else {
                let formatter = NumberFormatter()
                formatter.numberStyle = .ordinal
                arr.append(formatter.string(from: dayOfChanukah as NSNumber)! + " day of Chanukah")
            }
        }
        return arr
    }
    
    func addDayOfOmer(result:Array<String>) -> Array<String> {
        var arr = result
        let dayOfOmer = getDayOfOmer()
        if dayOfOmer != -1 {
            let formatter = NumberFormatter()
            formatter.numberStyle = .ordinal
            if Locale.isHebrewLocale() {
                let hebrewDateFormatter = HebrewDateFormatter()
                hebrewDateFormatter.hebrewFormat = true
                arr.append(hebrewDateFormatter.formatHebrewNumber(number: dayOfOmer).appending(" ימים לעומר (לפני השקיעה)"))
            } else {
                arr.append(formatter.string(from: dayOfOmer as NSNumber)! + " day of Omer (before sunset)")
            }
        }
        return arr
    }
    
    func yomTovAsString() -> String {
        let hebrewDateFormatter = HebrewDateFormatter()
        hebrewDateFormatter.transliteratedHolidays = ["Erev Pesach", "Pesach", "Chol Hamoed Pesach", "Pesach Sheni", "Erev Shavuot", "Shavuot", "Fast of the Seventeenth of Tammuz", "Tishah B'Av", "Tu B'Av", "Erev Rosh Hashana", "Rosh Hashana", "Fast of Gedalyah", "Erev Yom Kippur", "Yom Kippur", "Erev Succot", "Succot", "Chol Hamoed Succot", "Hoshana Rabbah", "Shemini Atzeret", "Shemini Atzeret & Simchat Torah", "Erev Chanukah", "Chanukah", "Fast of Asarah B'Tevet", "Tu B'Shevat", "Fast of Esther", "Purim", "Shushan Purim", "Purim Katan", "Rosh Chodesh", "Yom HaShoah", "Yom Hazikaron", "Yom Ha'atzmaut", "Yom Yerushalayim", "Lag La'Omer", "Shushan Purim Katan", "Isru Chag"]
        
        hebrewDateFormatter.hebrewFormat = Locale.isHebrewLocale()
        var yomtov = hebrewDateFormatter.formatYomTov(jewishCalendar: self).replacingOccurrences(of: "ל\"ג בעומר", with: "ל״ג לעומר")

        if yomtov.contains("Shemini Atzeret") {
            if inIsrael {
                yomtov = "Shemini Atzeret & Simchat Torah"
            }
        }
        if getYomTovIndex() == JewishCalendar.CHANUKAH {
            // Use the bare name in both languages so consecutive days match and the day number is only added once.
            yomtov = Locale.isHebrewLocale() ? "חנוכה" : "Chanukah"
        }
        if (isPurimMeshulash()) {
            if yomtov.isEmpty {
                yomtov = Locale.isHebrewLocale() ? "פורים משולש" : "Purim Meshulash"
            } else {// should never happen
                yomtov = yomtov.appending(" / \(Locale.isHebrewLocale() ? "פורים משולש" : "Purim Meshulash")")
            }
        }
        return yomtov
    }
    
    func isEruvTavshilimMadeToday() -> Bool {
        if (hasCandleLighting() && !isYomTovAssurBemelacha()) {// i.e. we are right before the Yom Tov starts and not into Yom Tov
            let tomorrow = tomorrow()
            let afterTomorrow = tomorrow.tomorrow()
            if (getDayOfWeek() == 4) {
                return tomorrow.isYomTovAssurBemelacha() && afterTomorrow.isYomTovAssurBemelacha();// two day Yom Tov going into shabbat
            }
            if (getDayOfWeek() == 5) {
                return tomorrow.isYomTovAssurBemelacha();// yom tov (1 or 2 days) going into shabbat
            }
        }
        return false;
    }
    
    internal func getThisWeeksHaftara() -> HaftarahReading {
        let temp = workingDate.addingTimeInterval(0)
        while getDayOfWeek() != 7 {//forward jewish calendar to saturday
            forward()
        }
        let haftorah = WeeklySephardicHaftarot.getThisWeeksHaftarah(jCal: self)
        workingDate = temp //reset
        return haftorah
    }
    
    func getThisWeeksParasha() -> String {
        let temp = workingDate.addingTimeInterval(0)
        while getDayOfWeek() != 7 {//forward jewish calendar to saturday
            forward()
        }
        let hebrewDateFormatter = HebrewDateFormatter()
        hebrewDateFormatter.hebrewFormat = true
        //now that we are on saturday, check the parasha
        let specialParasha = hebrewDateFormatter.formatSpecialParshah(jewishCalendar: self)
        var parasha = hebrewDateFormatter.formatParshah(parsha: getParshah())
        workingDate = temp //reset
        
        if !specialParasha.isEmpty {
            parasha += " / " + specialParasha
        }
        if !parasha.isEmpty {
            return parasha
        } else {
            return "No Weekly Parasha".localized()
        }
    }
    
    func getTachanun() -> String {
        let yomTovIndex = getYomTovIndex();
        if (isRoshChodesh()
            || yomTovIndex == JewishCalendar.PESACH_SHENI
            || yomTovIndex == JewishCalendar.LAG_BAOMER
            || yomTovIndex == JewishCalendar.TISHA_BEAV
            || yomTovIndex == JewishCalendar.TU_BEAV
            || yomTovIndex == JewishCalendar.EREV_ROSH_HASHANA
            || yomTovIndex == JewishCalendar.ROSH_HASHANA
            || yomTovIndex == JewishCalendar.EREV_YOM_KIPPUR
            || yomTovIndex == JewishCalendar.YOM_KIPPUR
            || yomTovIndex == JewishCalendar.TU_BESHVAT
            || yomTovIndex == JewishCalendar.PURIM_KATAN
            || yomTovIndex == JewishCalendar.SHUSHAN_PURIM_KATAN
            || yomTovIndex == JewishCalendar.PURIM
            || yomTovIndex == JewishCalendar.SHUSHAN_PURIM
            || isChanukah()
            || getJewishMonth() == JewishCalendar.NISSAN
            || (getJewishMonth() == JewishCalendar.SIVAN && getJewishDayOfMonth() <= 12)
            || (getJewishMonth() == JewishCalendar.TISHREI && getJewishDayOfMonth() >= 11)) {
            if (yomTovIndex == JewishCalendar.ROSH_HASHANA && getDayOfWeek() == 7) {//Edge case for rosh hashana that falls on shabbat (Shulchan Aruch, Chapter 598 and Chazon Ovadia page 185)
                return "צדקתך";
            }
            if Locale.isHebrewLocale() {
                return "לא אומרים תחנון";
            }
            return "No Tachanun today";
        }
        let yomTovIndexForNextDay = getYomTovIndexForNextDay();
        if (getDayOfWeek() == 6
            || yomTovIndexForNextDay == JewishCalendar.PURIM
            || yomTovIndexForNextDay == JewishCalendar.TISHA_BEAV
            || yomTovIndexForNextDay == JewishCalendar.CHANUKAH
            || yomTovIndexForNextDay == JewishCalendar.TU_BEAV
            || yomTovIndexForNextDay == JewishCalendar.TU_BESHVAT
            || yomTovIndexForNextDay == JewishCalendar.LAG_BAOMER
            || yomTovIndexForNextDay == JewishCalendar.PESACH_SHENI
            || yomTovIndexForNextDay == JewishCalendar.PURIM_KATAN
            || isErevRoshChodesh()) {
            if (getDayOfWeek() == 7) {
                if Locale.isHebrewLocale() {
                    return "לא אומרים תחנון";
                }
                return "No Tachanun today";
            }
            if (yomTovIndex == JewishCalendar.YOM_YERUSHALAYIM || yomTovIndex == JewishCalendar.YOM_HAATZMAUT) {
                if (Locale.isHebrewLocale()) {
                    return "יש אומרים תחנון בשחרית; אין תחנון במנחה";
                }
                return "Some say Tachanun in the morning; no Tachanun by mincha";
            }
            if Locale.isHebrewLocale() {
                return "אומרים תחנון רק בבוקר";
            }
            return "Tachanun only in the morning";
        }
        // According to Rabbi Meir Gavriel Elbaz, Rabbi Ovadiah would only skip tachanun on the day of Yom Yerushalayim itself as is the custom of the Yeshiva of Yechaveh Daat.
        // He WOULD say tachanun on Erev Yom Yerushalayim and on Yom Ha'atmaut. However, since there are disagreements (for example: Rabbi Yonatan Nacson writes that you may skip tachanun on both days), it was recommended for the app to just say that "Some say tachanun" on both days.
        if (yomTovIndex == JewishCalendar.YOM_YERUSHALAYIM || yomTovIndex == JewishCalendar.YOM_HAATZMAUT) {
            if Locale.isHebrewLocale() {
                return "יש אומרים תחנון";
            }
            return "Some say Tachanun today";
        }
        if (yomTovIndexForNextDay == JewishCalendar.YOM_YERUSHALAYIM || yomTovIndexForNextDay == JewishCalendar.YOM_HAATZMAUT) {
            if Locale.isHebrewLocale() {
                return "יש מדלגים תחנון במנחה";
            }
            return "Some skip Tachanun by mincha";
        }
        
        if (getDayOfWeek() == 7) {
            return "צדקתך";
        }
        if Locale.isHebrewLocale() {
            return "אומרים תחנון";
        }
        return "There is Tachanun today";
    }
    
    func getYomTovIndexForNextDay() -> Int {
        //set workingDate to next day
        let temp = workingDate.addingTimeInterval(0)
        forward()
        let yomTovIndexForTomorrow = getYomTovIndex()
        workingDate = temp //reset
        return yomTovIndexForTomorrow
    }
    
    func getHallelOrChatziHallel() -> String {
        let yomTovIndex = getYomTovIndex()
        let jewishMonth = getJewishMonth()
        let jewishDay = getJewishDayOfMonth()
        if (jewishMonth == JewishCalendar.NISSAN && jewishDay == 15) || (!inIsrael && jewishMonth == JewishCalendar.NISSAN && jewishDay == 16) || yomTovIndex == JewishCalendar.SHAVUOS || yomTovIndex == JewishCalendar.SUCCOS || yomTovIndex == JewishCalendar.SHEMINI_ATZERES || isSimchasTorah() || isCholHamoedSuccos() || isChanukah() {
            return "הלל שלם";
        } else if isRoshChodesh() || isCholHamoedPesach() || (jewishMonth == JewishCalendar.NISSAN && jewishDay == 21) || (!inIsrael && jewishMonth == JewishCalendar.NISSAN && jewishDay == 22) {
            return "חצי הלל";
        } else {
            return ""
        }
    }
    
    func getIsUlChaparatPeshaSaid() -> String {
        if isRoshChodesh() {
            if isJewishLeapYear(year: getJewishYear()) {
                let month = getJewishMonth()
                if month == JewishCalendar.TISHREI || month == JewishCalendar.CHESHVAN || month == JewishCalendar.KISLEV || month == JewishCalendar.TEVES || month == JewishCalendar.SHEVAT || month == JewishCalendar.ADAR || month == JewishCalendar.ADAR_II {
                    if Locale.isHebrewLocale() {
                        return "אומרים וּלְכַפָּרַת פֶּשַׁע";
                    }
                    return "Say וּלְכַפָּרַת פֶּשַׁע";
                } else {
                    if Locale.isHebrewLocale() {
                        return "לא אומרים וּלְכַפָּרַת פֶּשַׁע";
                    }
                    return "Do not say וּלְכַפָּרַת פֶּשַׁע";
                }
            } else {
                if Locale.isHebrewLocale() {
                    return "לא אומרים וּלְכַפָּרַת פֶּשַׁע";
                }
                return "Do not say וּלְכַפָּרַת פֶּשַׁע";
            }
        }
        return ""
    }
    
    func isOKToListenToMusic() -> String {
        if getDayOfOmer() >= 8 && getDayOfOmer() <= 32 {
            return "No Music".localized()
        } else if getJewishMonth() == JewishCalendar.TAMMUZ {
            if getJewishDayOfMonth() >= 17 {
                return "No Music".localized()
            }
        } else if getJewishMonth() == JewishCalendar.AV {
            if getJewishDayOfMonth() <= 9 || isTishaBav() {
                return "No Music".localized()
            }
        }
        return "";
    }
    
    func isSelichotSaid() -> Bool {
        if getJewishMonth() == JewishCalendar.ELUL {
            if !isRoshChodesh() {
                return true;
            }
        }
        return isAseresYemeiTeshuva();
    }
    
    func is3Weeks() -> Bool {
        if getJewishMonth() == JewishCalendar.TAMMUZ {
            return getJewishDayOfMonth() >= 17
        } else if getJewishMonth() == JewishCalendar.AV {
            return getJewishDayOfMonth() < 9
        }
        return false
    }
    
    func is9Days() -> Bool {
        if getJewishMonth() == JewishCalendar.AV {
            return getJewishDayOfMonth() < 9
        }
        return false
    }
    
    func isShevuahShechalBo() -> Bool {
        if getJewishMonth() != JewishCalendar.AV {
            return false
        }
        
        let backup = workingDate.addingTimeInterval(0)
        
        workingDate = Calendar(identifier: .hebrew).date(bySetting: .day, value: 9, of: workingDate)!
        
        if getDayOfWeek() == 1 || getDayOfWeek() == 7 {
            workingDate = backup// reset
            return false
        }
        workingDate = backup// reset
        
        let tishaBeav = Calendar(identifier: .hebrew).date(bySetting: .day, value: 8, of: workingDate)!
        let jewishCal = JewishCalendar()
        jewishCal.workingDate = tishaBeav
        
        var daysOfShevuahShechalBo = Array<Int>()
        
        while jewishCal.getDayOfWeek() != 7 {
            daysOfShevuahShechalBo.append(jewishCal.getJewishDayOfMonth())
            jewishCal.back()
        }
        return daysOfShevuahShechalBo.contains(getJewishDayOfMonth())
    }
    
    func getBirchatLevanaStatus() -> String {
        let molad = getMoladAsDate()
        
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone // the location's day, like the rest of the day's information
        
        let sevenDays = calendar.date(byAdding: .day, value: 7, to: molad)!
        
        if getJewishMonth() != JewishCalendar.AV {
            if calendar.isDate(workingDate, inSameDayAs: sevenDays) {
                return "Birkat Halevana starts tonight".localized();
            }
        } else {
            let ninthOfAv = self.copy();
            ninthOfAv.setJewishDayOfMonth(dayOfMonth: 9)
            if (getJewishDayOfMonth() < (ninthOfAv.getDayOfWeek() == 7 ? 10 : 9)) {// the fast is deferred to the 10th when the 9th is Shabbat
                return ""
            }
            if isTishaBav() {
                return "Birkat Halevana starts tonight".localized();
            }
        }
        
        if getJewishDayOfMonth() == 14 {
            return "Last night for Birkat Halevana".localized();
        }
        
        var hebrewCalendar = Calendar(identifier: .hebrew)
        hebrewCalendar.timeZone = timeZone
        let latest = hebrewCalendar.date(bySetting: .day, value: 14, of: sevenDays)!
        
        if workingDate.timeIntervalSince1970 > sevenDays.timeIntervalSince1970 && workingDate.timeIntervalSince1970 < latest.timeIntervalSince1970 {
            let format = DateFormatter()
            format.dateFormat = "MMM d"
            format.timeZone = timeZone
            if Locale.isHebrewLocale() {
                return "ברכת הלבנה עד ליל טו'"
            }
            return "Birkat Halevana until " + format.string(from: latest)
        }
        return ""
    }

    func getIsMashivHaruchOrMoridHatalSaid() -> String {
        if TefilaRules().isMashivHaruachRecited(jewishCalendar: self) {
            return "משיב הרוח"
        } else {
            return "מוריד הטל"
        }
    }
    
    func getIsBarcheinuOrBarechAleinuSaid() -> String {
        if TefilaRules().isVeseinBerachaRecited(jewishCalendar: self) {
            return "ברכנו";
        } else {
            return "ברך עלינו";
        }
    }
    
    func getSeasonalPrayerChanges() -> String {
        let rules = TefilaRules()
        if (rules.isMashivHaruachEndDate(jewishCalendar: self)) {
            return "במוסף מוריד הטל / ברכנו";
        }
        if (rules.isMashivHaruachStartDate(jewishCalendar: self)) {
            return "במוסף משיב הרוח / ברכנו";
        }
        if (rules.isVeseinTalUmatarStartDate(jewishCalendar: tomorrow())) {
            return "בערבית משיב הרוח / ברך עלינו";
        }
        return getIsMashivHaruchOrMoridHatalSaid() + " / " + getIsBarcheinuOrBarechAleinuSaid()
    }
    
    func isNightTikkunChatzotSaid() -> Bool {
        // These are all days that Tikkun Chatzot is not said at all, so we NOT it to know if Tikkun Chatzot IS said
        return !(getDayOfWeek() == 7 ||
                 isRoshHashana() ||
                 isYomKippur() ||
                 getYomTovIndex() == JewishCalendar.SUCCOS ||
                 isShminiAtzeres() ||
                 isSimchasTorah() ||
                 isPesach() || isShavuos());
    }
    
    func isDayTikkunChatzotSaid() -> Bool {
        // Tikkun Rachel is said during the daytime for the three weeks, but not in these cases. Tikkun Rachel IS said on Erev Tisha Beav
        let tachanun = getTachanun()
        return !((isErevRoshChodesh() && getJewishMonth() == JewishCalendar.TAMMUZ) ||// Use tammuz to check for erev rosh chodesh Av
                 isRoshChodesh() ||
                 getDayOfWeek() == 6 ||
                 getDayOfWeek() == 7 ||
                 tachanun == "No Tachanun today" || tachanun == "לא אומרים תחנון" ||
                 tachanun == "Tachanun only in the morning" || tachanun == "אומרים תחנון רק בבוקר")
    }
    
    func isOnlyTikkunLeiaSaid(forNightTikkun: Bool) -> Bool {
        if (forNightTikkun) {
            // These are days where we ONLY say Tikkun Leia
            return (isAseresYemeiTeshuva() ||
                    isCholHamoedSuccos() ||
                    getDayOfOmer() != -1 ||
                    (getInIsrael() && isShmitaYear()) ||
                    getTachanun() == "No Tachanun today" || getTachanun() == "לא אומרים תחנון" ||
                    isAfterMoladBeforeRoshChodesh());
            // Tikkun Rachel is also skipped in the house of a Mourner, Chatan, or Brit Milah (Specifically the father of the boy)
        } else { // for day tikkun, we do not say Tikkun Rachel if there is no tachanun
            return getTachanun() == "No Tachanun today" || getTachanun() == "לא אומרים תחנון";
        }
    }
    
    func isAfterMoladBeforeRoshChodesh() -> Bool {
        let currentDate = workingDate.addingTimeInterval(0)
        let currentHebrewMonth = getJewishMonth();
        while (currentHebrewMonth == getJewishMonth()) {
            forward() // go forward until the next month
        }
        let molad = getMoladAsDate(); // now we can get the molad for the next month
        workingDate = currentDate // reset
        while (!isRoshChodesh()) {
            forward() // go forward until the next rosh chodesh
        }
        let roshChodesh = workingDate
        workingDate = currentDate // reset
        return molad.timeIntervalSince1970 < Date().timeIntervalSince1970 && roshChodesh.timeIntervalSince1970 > Date().timeIntervalSince1970 && !isRoshChodesh(); // Tikkun Leia (only) is said if it is after the molad but before Rosh Chodesh, this condition is time based even though all the other methods are date based
    }
    
    /**
     * This method returns which year of the shmita cycle is the current hebrew year in.
     * 0 = Shmita, 1 = First Year, 2 = Second Year, 3 = Third Year, 4 = Fourth Year, 5 = Fifth Year, 6 = Sixth Year.
     *
     * @return an int indicating what year of the shmita cycle the current hebrew year is in.
     * NOTE: Some Rishonim hold that the year of shmita is a year off.
     */
    func getYearOfShmitaCycle() -> Int {
        return getJewishYear() % 7
    }
    
    func isPurimMeshulash() -> Bool {
        let yesterday = copy()
        yesterday.back() // Move to yesterday
        return yesterday.getYomTovIndex() == JewishCalendar.SHUSHAN_PURIM && yesterday.getDayOfWeek() == 7
    }
}

public extension AstronomicalCalendar {
    
    /// Chatzot Layla. A ROYZmanimCalendar gives the website's (its getChatzosHalayla); otherwise halfway between today's and
    /// tomorrow's transits, or solar midnight when there is no transit.
    func getSolarMidnightIfSunTransitNil() -> Date? {
        if let calendar = self as? ROYZmanimCalendar {
            return calendar.getChatzosHalayla()
        }
        let sunTransit = getSunTransit(startOfDay: getSunrise(), endOfDay: getSunset())
        workingDate = workingDate.addingTimeInterval(86400)
        let sunTransitTomorrow = getSunTransit(startOfDay: getSunrise(), endOfDay: getSunset())
        workingDate = workingDate.addingTimeInterval(-86400)
        
        if sunTransit == nil || sunTransitTomorrow == nil {
            return getSolarMidnight()
        }
        
        let offset = ((sunTransitTomorrow!.timeIntervalSince1970 - sunTransit!.timeIntervalSince1970) / 2)
        
        return AstronomicalCalendar.getTimeOffset(
            time: sunTransit,
            offset: offset)
    }
}

public extension ComprehensiveZmanimCalendar {
    
    /// The sunset to show (and to decide "after sunset" by): a ROYZmanimCalendar's getShkiya (the listed sunset, which with a
    /// base level may differ from the one the seasonal hours end at); otherwise the sunset by the elevation setting.
    func getShkiyaOrSunsetBasedOnElevationSetting() -> Date? {
        if let calendar = self as? ROYZmanimCalendar {
            return calendar.getShkiya()
        }
        return getSunsetBasedOnElevationSetting()
    }
    
    /// Candle lighting, candleLightingOffset minutes before sunset. A ROYZmanimCalendar gives the website's (the class's
    /// getCandleLighting: before the listed sunset); otherwise before the sunset by the elevation setting, as the app did.
    /// (KosherSwift's own getCandleLighting counts from the sea-level sunset with a plag hamincha floor; not used here.)
    func getCandleLightingBasedOnSettings() -> Date? {
        if let calendar = self as? ROYZmanimCalendar {
            return calendar.getCandleLighting()
        }
        return ZmanimCalendar.getTimeOffset(time: getSunsetBasedOnElevationSetting(), offset: -Double(getCandleLightingOffset()) * ZmanimCalendar.MINUTE_SECONDS)
    }
    
    /// Chatzot. A ROYZmanimCalendar gives the website's (the astronomical transit, its getChatzosHayom); otherwise halfway
    /// between sunrise and sunset by the elevation setting.
    func getChatzot() -> Date? {
        if let calendar = self as? ROYZmanimCalendar {
            return calendar.getChatzosHayom()
        }
        return getChatzos(begin: getSunriseBasedOnElevationSetting(), end: getSunsetBasedOnElevationSetting()) ?? getSunTransit()
    }
    
    /// Mincha Gedola: the later of 30 minutes and half a seasonal hour after chatzot. A ROYZmanimCalendar gives the
    /// website's (its getMinchaGedolaGRAGreaterThan30, after the astronomical chatzot).
    func getMinchaGedolaGreaterThan30() -> Date? {
        if let calendar = self as? ROYZmanimCalendar {
            return calendar.getMinchaGedolaGRAGreaterThan30()
        }
        let minchaGedola30 = ComprehensiveZmanimCalendar.getTimeOffset(time: getChatzot(), offset: 30 * ComprehensiveZmanimCalendar.MINUTE_SECONDS)
        guard let minchaGedola = getMinchaGedolaGRA(), let minchaGedola30 else {
            return minchaGedola30
        }
        return minchaGedola30 > minchaGedola ? minchaGedola30 : minchaGedola
    }
    
    func getAlotHashachar(defaults: UserDefaults) -> Date? {
        if defaults.bool(forKey: "LuachAmudeiHoraah") {
            return getAlosAmudeiHoraah()
        } else {
            return getAlos72Zmanis()
        }
    }
    
    func getPlagHamincha(defaults: UserDefaults) -> Date? {
        if defaults.bool(forKey: "LuachAmudeiHoraah") {
            return getPlagHaminchaYalkutYosefAmudeiHoraah()
        } else {
            return getPlagHaminchaYalkutYosef()
        }
    }
    
    func getTzeitHacochavim(defaults: UserDefaults) -> Date? {
        if defaults.bool(forKey: "LuachAmudeiHoraah") {
            return getTzaisAmudeiHoraah()
        } else {
            return getTzais13Point5MinutesZmanis()
        }
    }
    
    /// Shabbat ends by Luach Amudei Horaah (7.165 degrees). A ROYZmanimCalendar gives the website's (its
    /// getTzaisShabbosAmudeiHoraah: moved by the evening's haze when the haze switch is on, no 20-minute floor);
    /// otherwise 7.165 degrees, at least 20 minutes after sunset and at most solar midnight.
    func getTzeitShabbatAmudeiHoraah() -> Date? {
        if let calendar = self as? ROYZmanimCalendar {
            return calendar.getTzaisShabbosAmudeiHoraah()
        }
        let tzait = getDegreeTzet(degree: 7.165)
        if let tzait, let twentyMinutes = getTzaisAteretTorah(minutes: 20) {
            if twentyMinutes > tzait {
                return twentyMinutes
            }
            if let solarMidnight = getSolarMidnight(), solarMidnight < tzait {
                return solarMidnight
            }
        }
        return tzait
    }

    func getDegreeTzet(degree: Double) -> Date? {
        let tzait = getSunsetOffsetByDegrees(offsetZenith: AstronomicalCalendar.GEOMETRIC_ZENITH + degree)
        let midnight = getSolarMidnight()
        guard let tzait, midnight == nil || tzait <= midnight! else {
            return degree > 5.2 ? getDegreeTzet(degree: 5.2) : midnight
        }
        return tzait
    }

    func getTzeitShabbatAmudeiHoraahLesserThan40() -> Date? {
        guard let ateretTorah = getTzaisAteretTorah() else { return getTzeitShabbatAmudeiHoraah() }
        guard let amudeiHoraah = getTzeitShabbatAmudeiHoraah() else { return ateretTorah }
        return min(ateretTorah, amudeiHoraah)
    }

    func getShabbatEnds(defaults: UserDefaults) -> Date? {
        ateretTorahSunsetOffset = Double(ZmanimFactory.shabbatOffset(defaults: defaults))
        if defaults.bool(forKey: "overrideAHEndShabbatTime") {// if user wants to override
            if defaults.integer(forKey: "endOfShabbatOpinion") == 1 || defaults.object(forKey: "endOfShabbatOpinion") == nil {
                return getTzaisAteretTorah()
            } else if defaults.integer(forKey: "endOfShabbatOpinion") == 2 {
                return getTzeitShabbatAmudeiHoraah()
            } else {
                return getTzeitShabbatAmudeiHoraahLesserThan40()
            }
        }
        return defaults.bool(forKey: "LuachAmudeiHoraah") ? getTzeitShabbatAmudeiHoraah() : getTzaisAteretTorah()
    }
    
    func getTzeit20MinutesZmanit() -> Date? {
        let seasonalHour = getShaahZmanisGRA()
        if seasonalHour != nil {
            return AstronomicalCalendar.getTimeOffset(time: getSunsetBasedOnElevationSetting(), offset: seasonalHour! / 3)
        } else {
            return nil
        }
    }
    
    func getSecondAshmora() -> Date? {
        let clonedCal: ZmanimCalendar
        if self is ROYZmanimCalendar {
            clonedCal = copy() // the same data and elevation rule
        } else {
            clonedCal = ZmanimCalendar(location: getGeoLocation())
            clonedCal.useElevation = useElevation
        }
        clonedCal.workingDate = workingDate.addingTimeInterval(86400)
        let sunsetForToday = getSunsetBasedOnElevationSetting();
        let sunriseForTomorrow = clonedCal.getSunriseBasedOnElevationSetting();
        return getShaahZmanisBasedZman(startOfDay: sunsetForToday, endOfDay: sunriseForTomorrow, hours: 4);
    }
    
    func isNowBeforeSecondAshmora() -> Bool {
        let now = Date();
        let solarMidnight = getSolarMidnight();
        var secondAshmora = getSecondAshmora();
        let calendar = Calendar.current
        // Handle possible edge case when solarMidnight is actually for tomorrow
        if (solarMidnight != nil && calendar.component(.hour, from: now) < 3 && calendar.component(.hour, from: solarMidnight!) < 3) {
            workingDate = workingDate.addingTimeInterval(-86400)
            secondAshmora = getSecondAshmora();
            workingDate = workingDate.addingTimeInterval(86400) // reset
        }
        return now < secondAshmora ?? Date()
    }
    
    func isNowAfterHalachicSolarMidnight(defaults: UserDefaults) -> Bool {
        let now = Date();
        let alotHashachar = getAlotHashachar(defaults: defaults)
        var solarMidnight = getSolarMidnight()
        if (now > alotHashachar ?? Date() && now < solarMidnight ?? Date()) {
            return false;
        } else if (now < alotHashachar ?? Date()) {
            workingDate = workingDate.addingTimeInterval(-86400)
            solarMidnight = getSolarMidnight()
            workingDate = workingDate.addingTimeInterval(86400) // reset
            return now > solarMidnight ?? Date()
        } else {
            return true
        }
    }
}

public extension String {
    func replace(_ target: String, _ replacement: String) -> String {
        return self.replacingOccurrences(of: target, with: replacement)
    }
    
    func localized() -> String {
        return NSLocalizedString(self, comment: self)
    }
    
    func addingShabbatOpinion(defaults: UserDefaults) -> String {
        if self.contains("Shabbat Ends") || self.contains("Chag Ends") || self.contains("צאת שבת") || self.contains("צאת חג") {
            var opinion = " (7.165°)"
            let minutes = ZmanimFactory.shabbatOffset(defaults: defaults)
            if defaults.bool(forKey: "overrideAHEndShabbatTime") {// if user wants to override
                if defaults.integer(forKey: "endOfShabbatOpinion") == 1 || defaults.object(forKey: "endOfShabbatOpinion") == nil {
                    opinion = " (\(minutes))"
                } else if defaults.integer(forKey: "endOfShabbatOpinion") == 2 {
                    // do nothing
                } else {
                    opinion = ""
                }
            } else if !defaults.bool(forKey: "LuachAmudeiHoraah") {
                opinion = " (\(minutes))"
            }
            return self.appending(opinion)
        }
        return self
    }
    
    func removingNekudot() -> String {
        // This pattern targets Hebrew diacritics but explicitly excludes \u05BE (Maqaf)
        // It looks for characters in the range \u0591 to \u05C7, excluding \u05BE
        return self.replacingOccurrences(
            of: "(?![\\u05BE])[\\u0591-\\u05C7]",
            with: "",
            options: .regularExpression
        )
    }
}

public extension Locale {
    static func isHebrewLocale() -> Bool {
        return Locale.current.localizedString(forIdentifier: "he") == "עברית"
    }
}

public extension Date {    
    func format(defaults: UserDefaults, timezone: TimeZone, secondTreatment: SecondTreatment) -> String {
        let dateFormatterYesSeconds = DateFormatter()
        dateFormatterYesSeconds.dateFormat = (Locale.isHebrewLocale() ? "H" : "h")
            + ":mm:ss"
            + (Locale.isHebrewLocale() ? "" : " aa")
        let dateFormatterNoSeconds = DateFormatter()
        dateFormatterNoSeconds.dateFormat = (Locale.isHebrewLocale() ? "H" : "h")
            + ":mm"
            + (Locale.isHebrewLocale() ? "" : " aa")
        dateFormatterYesSeconds.timeZone = timezone
        dateFormatterNoSeconds.timeZone = timezone
        
        if secondTreatment == .alwaysDisplay || defaults.bool(forKey: "showSeconds") {
            return dateFormatterYesSeconds.string(from: self)
        } else {
            guard let seconds = Calendar.current.dateComponents([.second], from: self).second else { return "XX:XX" }
            if (seconds > 40) || seconds > 20 && secondTreatment == .roundLater {
                return dateFormatterNoSeconds.string(from: self.addingTimeInterval(60))
            } else {
                return dateFormatterNoSeconds.string(from: self)
            }
        }
    }
}

public extension TimeZone {
    func corrected() -> TimeZone {
        var id = identifier
        if identifier == "Asia/Gaza" || identifier == "Asia/Hebron" {
            id = "Asia/Jerusalem"
        }
        return TimeZone(identifier: id) ?? TimeZone.current
    }
}

public extension HebrewDateFormatter {
    func withCorrectEnglishMonths() -> HebrewDateFormatter {
        let hdf = HebrewDateFormatter()
        hdf.setTransliteratedMonthList(transliteratedMonths: ["Tishri", "Ḥeshvan", "Kislev", "Tevet", "Shevat", "Adar", "Adar II", "Nissan", "Iyar", "Sivan", "Tammuz", "Av", "Elul" , "Adar I"])
        return hdf
    }
}

public extension UIColor {
    func toHex() -> String {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        
        guard self.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return "#000000"
        }
        
        let hexRed = String(format: "%02X", Int(red * 255))
        let hexGreen = String(format: "%02X", Int(green * 255))
        let hexBlue = String(format: "%02X", Int(blue * 255))
        
        return "#\(hexRed)\(hexGreen)\(hexBlue)"
    }
}

public extension UserDefaults {
    static func getMyUserDefaults() -> UserDefaults { // convenience method
        UserDefaults(suiteName: "group.com.elyjacobi.Rabbi-Ovadiah-Yosef-Calendar") ?? .standard
    }
}
