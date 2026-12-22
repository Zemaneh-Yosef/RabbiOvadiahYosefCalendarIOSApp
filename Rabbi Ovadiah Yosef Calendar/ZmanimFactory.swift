//
//  ZmanimFactory.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by Elyahu Jacobi on 1/31/25.
//

import Foundation
import KosherSwift
import ROYZmanimKit

class ZmanimFactory {
    
    public static func addZmanim(list:Array<ZmanListEntry>, defaults: UserDefaults, zmanimCalendar: ROYZmanimCalendar, jewishCalendar: JewishCalendar, add66Misheyakir: Bool = false, isForWeeklyZmanim: Bool = false) -> Array<ZmanListEntry> {
        let useAHZmanim = defaults.bool(forKey: "LuachAmudeiHoraah")
        var temp = list
        let zmanimNames = ZmanimTimeNames(defaults: defaults)
        temp += dawn(defaults: defaults, zmanimCalendar: zmanimCalendar, jewishCalendar: jewishCalendar)
        temp.append(ZmanListEntry(title: zmanimNames.getTalitTefilinString(),
                                  desc: "Talit And Tefilin",
                                  zman: useAHZmanim ? zmanimCalendar.getMisheyakir60AmudeiHoraah() : zmanimCalendar.getMisheyakir60MinutesZmanis(),
                                  type: .misheyakir60Zman,
                                  secondTreatment: .roundLater))
        if add66Misheyakir {
            temp.append(ZmanListEntry(title: zmanimNames.getTalitTefilinString().appending(" (66)"),
                                      zman: useAHZmanim ? zmanimCalendar.getMisheyakir66AmudeiHoraah() : zmanimCalendar.getMisheyakir66MinutesZmanis(),
                                      type: .misheyakir66Zman,
                                      secondTreatment: .roundLater))
        }
        if defaults.bool(forKey: "ShowElevatedSunrise") {
            temp.append(ZmanListEntry(title: "\(zmanimNames.getHaNetzString()) \(zmanimNames.getElevatedString())",
                                      zman: zmanimCalendar.getSunrise(),
                                      type: .hanetzZman,
                                      secondTreatment: .roundLater))
        }
        let visibleSunrise = zmanimCalendar.getHaNetz()
        if visibleSunrise != nil {
            temp.append(ZmanListEntry(title: zmanimNames.getHaNetzString(),
                                      desc: "Sunrise",
                                      zman: visibleSunrise,
                                      type: .hanetzZman,
                                      secondTreatment: zmanimCalendar.isHaNetzWeatherBased ? .alwaysDisplay : .roundLater,
                                      isVisibleSunriseZman: true))
        } else {
            temp.append(ZmanListEntry(title: "\(zmanimNames.getHaNetzString()) (\(zmanimNames.getMishorString()))",
                                      desc: "Sunrise",
                                      zman: zmanimCalendar.getHaNetzFallback(),
                                      type: .hanetzZman,
                                      secondTreatment: .roundLater))
        }
        if visibleSunrise != nil && defaults.bool(forKey: "alwaysShowMishorSunrise") {
            temp.append(ZmanListEntry(title: "\(zmanimNames.getHaNetzString()) (\(zmanimNames.getMishorString()))",
                                      zman: zmanimCalendar.getSeaLevelSunrise(),
                                      type: .hanetzZman,
                                      secondTreatment: .roundLater))
        }
        temp.append(ZmanListEntry(title: zmanimNames.getShmaMgaString(),
                                  desc: "Sof Zman Shma MGA", 
                                  zman: useAHZmanim ? zmanimCalendar.getSofZmanShmaMGA72MinutesZmanisAmudeiHoraah() : zmanimCalendar.getSofZmanShmaMGA72MinutesZmanis(),
                                  type: .sofZmanShmaMGAZman,
                                  secondTreatment: .roundEarlier))
        if (jewishCalendar.isBirkasHachamah()) {
            temp.append(ZmanListEntry(title: zmanimNames.getBirkatHachamaString(),
                                      zman: zmanimCalendar.getSofZmanShmaGRA(),
                                      type: .birkatHachmahZman,
                                      isNoteworthyZman: true,
                                      secondTreatment: .roundEarlier))
        }
        temp.append(ZmanListEntry(title: zmanimNames.getShmaGraString(),
                                  desc: "Sof Zman Shma GRA",
                                  zman: zmanimCalendar.getSofZmanShmaGRA(),
                                  type: .sofZmanShmaGRAZman,
                                  secondTreatment: .roundEarlier))
        if jewishCalendar.getYomTovIndex() == JewishCalendar.EREV_PESACH {
            temp.append(ZmanListEntry(title: zmanimNames.getAchilatChametzString(),
                                      desc: "Achilat Chametz",
                                      zman: useAHZmanim ? zmanimCalendar.getSofZmanAchilatChametzAmudeiHoraah() : zmanimCalendar.getSofZmanTfilaMGA72MinutesZmanis(),
                                      type: .sofZmanAchilatChametzZman,
                                      isNoteworthyZman: true,
                                      secondTreatment: .roundEarlier))
            temp.append(ZmanListEntry(title: zmanimNames.getBrachotShmaString(),
                                      desc: "Sof Zman Tefila",
                                      zman: zmanimCalendar.getSofZmanTfilaGRA(),
                                      type: .sofZmanBerachotShmaZman,
                                      secondTreatment: .roundEarlier))
            temp.append(ZmanListEntry(title: zmanimNames.getBiurChametzString(),
                                      desc: "Biur Chametz",
                                      zman: useAHZmanim ? zmanimCalendar.getSofZmanBiurChametzMGAAmudeiHoraah() : zmanimCalendar.getSofZmanBiurChametzMGA72MinutesZmanis(),
                                      type: .sofZmanBiurChametzZman,
                                      isNoteworthyZman: true,
                                      secondTreatment: .roundEarlier))
        } else {
            temp.append(ZmanListEntry(title: zmanimNames.getBrachotShmaString(),
                                      desc: "Sof Zman Tefila",
                                      zman: zmanimCalendar.getSofZmanTfilaGRA(),
                                      type: .sofZmanBerachotShmaZman,
                                      secondTreatment: .roundEarlier))
        }
        zmanimCalendar.useAstronomicalChatzos = false
        temp.append(ZmanListEntry(title: zmanimNames.getChatzotString(),
                                  desc: "Chatzot",
                                  zman: zmanimCalendar.getChatzot(),
                                  type: .chatzotZman,
                                  secondTreatment: .roundEarlier))
        temp.append(ZmanListEntry(title: zmanimNames.getMinchaGedolaString(),
                                  desc: "Mincha Gedolah",
                                  zman: zmanimCalendar.getMinchaGedolaGreaterThan30(),
                                  type: .minchaGedolahZman,
                                  secondTreatment: .roundLater))
        temp.append(ZmanListEntry(title: zmanimNames.getMinchaKetanaString(),
                                  desc: "Mincha Ketana",
                                  zman: zmanimCalendar.getMinchaKetanaGRA(),
                                  type: .minchaKetanaZman,
                                  secondTreatment: .roundLater))
        temp.append(ZmanListEntry(title: "\(zmanimNames.getPlagHaminchaString()) (\(zmanimNames.getHalachaBerurahString()))",
                                  desc: "Plag HaMincha Halacha Berurah",
                                  zman: zmanimCalendar.getPlagHaminchaGRA(),
                                  type: .plagHaminchaHBZman,
                                  secondTreatment: .roundLater))
        temp.append(ZmanListEntry(title: "\(zmanimNames.getPlagHaminchaString()) (\(zmanimNames.getYalkutYosefString()))",
                                  desc: "Plag HaMincha Yalkut Yosef",
                                  zman: useAHZmanim ? zmanimCalendar.getPlagHaminchaYalkutYosefAmudeiHoraah() : zmanimCalendar.getPlagHaminchaYalkutYosef(),
                                  type: .plagHaminchaYYZman,
                                  secondTreatment: .roundLater))
        if (jewishCalendar.hasCandleLighting() && !jewishCalendar.isAssurBemelacha()) || jewishCalendar.getDayOfWeek() == 6 {
            let offset = candleLightingOffset(defaults: defaults)
            zmanimCalendar.candleLightingOffset = Double(offset)
            temp.append(ZmanListEntry(title: "\(zmanimNames.getCandleLightingString()) (\(offset))",
                                      desc: "Candle Lighting",
                                      zman: zmanimCalendar.getCandleLighting(),
                                      type: .candlelightingZman,
                                      isNoteworthyZman: true,
                                      secondTreatment: .roundEarlier))
        }
        if defaults.bool(forKey: "showWhenShabbatChagEnds") && !isForWeeklyZmanim {
            if jewishCalendar.isTomorrowShabbosOrYomTov() {
                jewishCalendar.forward()
                zmanimCalendar.workingDate = jewishCalendar.workingDate// go to the next day
                if !jewishCalendar.isTomorrowShabbosOrYomTov() {// only add if shabbat/chag actually ends
                    if defaults.bool(forKey: "showRegularWhenShabbatChagEnds") {
                        temp = addShabbatEndsZman(list: temp,
                                                  zmanimCalendar: zmanimCalendar,
                                                  jewishCalendar: jewishCalendar,
                                                  zmanimNames: zmanimNames,
                                                  defaults: defaults,
                                                  useAHZmanim: useAHZmanim,
                                                  isForCandLighting: false,
                                                  isForTommorow: true)
                    }
                    if defaults.bool(forKey: "showRTWhenShabbatChagEnds") {
                        temp = addRTZman(list: temp,
                                         zmanimCalendar: zmanimCalendar,
                                         jewishCalendar: jewishCalendar,
                                         zmanimNames: zmanimNames,
                                         defaults: defaults,
                                         useAHZmanim: useAHZmanim,
                                         isForTommorow: true)
                    }
                }
                jewishCalendar.back()
                zmanimCalendar.workingDate = jewishCalendar.workingDate//go back
            }
        }
        if jewishCalendar.tomorrow().isTishaBav() {
            temp.append(ZmanListEntry(title: zmanimNames.getTaanitString() + zmanimNames.getStartsString(),
                                      zman: zmanimCalendar.getListedSunset(),
                                      type: .fastStartsTishaBavZman,
                                      secondTreatment: .roundEarlier))
        }
        temp.append(ZmanListEntry(title: zmanimNames.getSunsetString(),
                                  desc: "Sunset",
                                  zman: zmanimCalendar.getListedSunset(),
                                  type: .sunsetZman,
                                  secondTreatment: .roundEarlier))
        temp.append(ZmanListEntry(title: zmanimNames.getTzaitHacochavimString(),
                                  desc: "Tzeit Hacochavim",
                                  zman: useAHZmanim ? zmanimCalendar.getTzaisAmudeiHoraah() : zmanimCalendar.getTzais13Point5MinutesZmanis(),
                                  type: .tzetHakokhavimZman,
                                  secondTreatment: .roundLater))
        temp.append(ZmanListEntry(title: "\(zmanimNames.getTzaitHacochavimString()) \(zmanimNames.getLChumraString())",
                                  desc: "Tzeit Hacochavim (Stringent)",
                                  zman: useAHZmanim ? zmanimCalendar.getTzaisAmudeiHoraahLChumra() : zmanimCalendar.getTzeit20MinutesZmanit(),
                                  type: .tzetHakokhavimLChumraZman,
                                  secondTreatment: .roundLater))
        if (jewishCalendar.hasCandleLighting() && jewishCalendar.isAssurBemelacha()) && jewishCalendar.getDayOfWeek() != 6 {
            if jewishCalendar.getDayOfWeek() == 7 {
                temp = addShabbatEndsZman(list: temp,
                                          zmanimCalendar: zmanimCalendar,
                                          jewishCalendar: jewishCalendar,
                                          zmanimNames: zmanimNames,
                                          defaults: defaults,
                                          useAHZmanim: useAHZmanim,
                                          isForCandLighting: true,
                                          isForTommorow: false)
            } else {// just yom tov
                temp.append(ZmanListEntry(title: zmanimNames.getCandleLightingString(),
                                          zman: useAHZmanim ? zmanimCalendar.getTzaisAmudeiHoraahLChumra() : zmanimCalendar.getTzeit20MinutesZmanit(),
                                          type: .candlelightingZman,
                                          isNoteworthyZman: true,
                                          secondTreatment: .roundLater))
            }
        }
        if jewishCalendar.isRegularTaanis() {
            temp.append(ZmanListEntry(title: zmanimNames.getTzaitString() + zmanimNames.getTaanitString() + zmanimNames.getEndsString(),
                                      desc: "Fast Ends",
                                      zman: useAHZmanim ? zmanimCalendar.getTzaisAmudeiHoraahLChumra() : zmanimCalendar.getTzeit20MinutesZmanit(),
                                      type: .fastEndsZman,
                                      isNoteworthyZman: true,
                                      secondTreatment: .roundLater))
        }
        if jewishCalendar.isAssurBemelacha() && !jewishCalendar.hasCandleLighting() {
            temp = addShabbatEndsZman(list: temp,
                                      zmanimCalendar: zmanimCalendar,
                                      jewishCalendar: jewishCalendar,
                                      zmanimNames: zmanimNames,
                                      defaults: defaults,
                                      useAHZmanim: useAHZmanim,
                                      isForCandLighting: false,
                                      isForTommorow: false)
            temp = addRTZman(list: temp,
                             zmanimCalendar: zmanimCalendar,
                             jewishCalendar: jewishCalendar,
                             zmanimNames: zmanimNames,
                             defaults: defaults,
                             useAHZmanim: useAHZmanim,
                             isForTommorow: false)
            var index = 0
            for var zman in temp {
                if zman.title == zmanimNames.getTzaitHacochavimString() || zman.title == zmanimNames.getTzaitHacochavimString() + " " + zmanimNames.getLChumraString() {
                    zman.shouldBeDimmed = true
                    temp.remove(at: index)
                    temp.insert(zman, at: index)
                }
                index+=1
            }
        } else if jewishCalendar.getDayOfWeek() == 7 {// always add RT for shabbat
            temp = addRTZman(list: temp,
                             zmanimCalendar: zmanimCalendar,
                             jewishCalendar: jewishCalendar,
                             zmanimNames: zmanimNames,
                             defaults: defaults,
                             useAHZmanim: useAHZmanim,
                             isForTommorow: false)
        } else if defaults.bool(forKey: "alwaysShowRT") {
            if !(jewishCalendar.isAssurBemelacha() && !jewishCalendar.hasCandleLighting()) {
                temp = addRTZman(list: temp,
                                 zmanimCalendar: zmanimCalendar,
                                 jewishCalendar: jewishCalendar,
                                 zmanimNames: zmanimNames,
                                 defaults: defaults,
                                 useAHZmanim: useAHZmanim,
                                 isForTommorow: false)
            }
        }
        temp.append(chatzotLayla(defaults: defaults, zmanimCalendar: zmanimCalendar))
        return temp
    }

    /// The first zman of a day's list: dawn, and on a fast day its start.
    private static func dawn(defaults: UserDefaults, zmanimCalendar: ROYZmanimCalendar, jewishCalendar: JewishCalendar) -> [ZmanListEntry] {
        let useAHZmanim = defaults.bool(forKey: "LuachAmudeiHoraah")
        let zmanimNames = ZmanimTimeNames(defaults: defaults)
        var temp: [ZmanListEntry] = []
        if jewishCalendar.isRegularTaanis() && jewishCalendar.getYomTovIndex() != JewishCalendar.TISHA_BEAV {
            temp.append(ZmanListEntry(title: zmanimNames.getTaanitString() + zmanimNames.getStartsString(),
                                      zman: useAHZmanim ? zmanimCalendar.getAlosAmudeiHoraah() : zmanimCalendar.getAlos72Zmanis(),
                                      type: .fastStartsNonTishaBavZman,
                                      secondTreatment: .roundEarlier))
        }
        temp.append(ZmanListEntry(title: zmanimNames.getAlotString(),
                                  desc: "Alot Hashachar",
                                  zman: useAHZmanim ? zmanimCalendar.getAlosAmudeiHoraah() : zmanimCalendar.getAlos72Zmanis(),
                                  type: .alotHashacharZman,
                                  secondTreatment: .roundEarlier))
        return temp
    }

    /// The last zman of a day's list. It needs no sunrise or sunset, so it is known without the day's weather.
    private static func chatzotLayla(defaults: UserDefaults, zmanimCalendar: ROYZmanimCalendar) -> ZmanListEntry {
        ZmanListEntry(title: ZmanimTimeNames(defaults: defaults).getChatzotLaylaString(),
                      desc: "Chatzot Layla",
                      zman: zmanimCalendar.getSolarMidnight(),
                      type: .chatzotLaylaZman,
                      secondTreatment: .roundLater)
    }

    /// The next `count` zmanim after `now`, in time order, from the lists the app shows (nil: all of today's and tomorrow's). Only
    /// what can hold them is calculated: today's list; last night's chatzot, which may be after 12 AM (the rest of yesterday's list
    /// has passed by then, up to about 62 degrees north or south, where the nights are always long enough); and tomorrow's list once
    /// today's hasn't enough left (only tomorrow's dawn, for the single next zman). The calendars passed in are left as they are.
    static func upcomingZmanim(after now: Date = Date(), count: Int?, defaults: UserDefaults, zmanimCalendar: ROYZmanimCalendar, jewishCalendar: JewishCalendar, add66Misheyakir: Bool = false) -> [ZmanListEntry] {
        let zmanCal = zmanimCalendar.copy()
        let jCal = jewishCalendar.copy()
        var placeCalendar = Calendar(identifier: .gregorian)
        placeCalendar.timeZone = zmanCal.geoLocation.timeZone
        func setDay(_ offset: Int) {
            let day = placeCalendar.date(byAdding: .day, value: offset, to: now) ?? now.addingTimeInterval(Double(offset) * 86400)
            zmanCal.workingDate = day
            jCal.workingDate = day
        }
        setDay(-1)
        var zmanim = [chatzotLayla(defaults: defaults, zmanimCalendar: zmanCal)]
        setDay(0)
        zmanim = addZmanim(list: zmanim, defaults: defaults, zmanimCalendar: zmanCal, jewishCalendar: jCal, add66Misheyakir: add66Misheyakir)

        // today's list may also hold times of tomorrow (when Shabbat or Yom Tov ends): those come after tomorrow's own first zmanim
        let tonight = zmanCal.getSolarMidnight() ?? .distantFuture
        let left = zmanim.filter { $0.zman.map { $0 > now && $0 <= tonight } ?? false }.count
        if count.map({ left < $0 }) ?? true {
            setDay(1)
            let tomorrowsDawn = count == 1 ? dawn(defaults: defaults, zmanimCalendar: zmanCal, jewishCalendar: jCal) : []
            if tomorrowsDawn.contains(where: { $0.zman != nil }) {
                zmanim += tomorrowsDawn
            } else {
                zmanim = addZmanim(list: zmanim, defaults: defaults, zmanimCalendar: zmanCal, jewishCalendar: jCal, add66Misheyakir: add66Misheyakir)
            }
        }
        let upcoming = zmanim.filter { ($0.zman ?? .distantPast) > now }.sorted { $0.zman! < $1.zman! }
        return count.map { Array(upcoming.prefix($0)) } ?? upcoming
    }
    
    /// Minutes before sunset for candle lighting: the user's setting, or 20 by default. Shown as a whole number (20, not 20.0).
    public static func candleLightingOffset(defaults: UserDefaults) -> Int {
        if defaults.object(forKey: "candleLightingOffset") != nil {
            return defaults.integer(forKey: "candleLightingOffset")
        }
        return 20
    }

    public static func shabbatOffset(defaults: UserDefaults) -> Int {
        let inIsrael = defaults.bool(forKey: "inIsrael")
        guard defaults.object(forKey: "shabbatOffset") != nil else { return inIsrael ? 30 : 40 }
        let offset = defaults.integer(forKey: "shabbatOffset")
        return inIsrael && offset == 40 ? 30 : offset
    }
    
    private static func addShabbatEndsZman(list: Array<ZmanListEntry>, zmanimCalendar: ROYZmanimCalendar, jewishCalendar: JewishCalendar, zmanimNames: ZmanimTimeNames, defaults: UserDefaults, useAHZmanim: Bool, isForCandLighting: Bool, isForTommorow: Bool) -> Array<ZmanListEntry> {
        var temp = list
        zmanimCalendar.ateretTorahSunsetOffset = Double(shabbatOffset(defaults: defaults))
        var endShabbat = ZmanListEntry(title: zmanimNames.getTzaitString() + getShabbatAndOrChag(defaults: defaults, jewishCalendar: jewishCalendar) + zmanimNames.getEndsString(),
                                       zman: useAHZmanim ? zmanimCalendar.getTzeitShabbatAmudeiHoraah() : zmanimCalendar.getTzaisAteretTorah(),
                                       type: isForCandLighting ? .candlelightingZman : .shabbatChagEndsZman)
        
        if defaults.bool(forKey: "overrideAHEndShabbatTime") {// if user wants to override
            if defaults.integer(forKey: "endOfShabbatOpinion") == 1 || defaults.object(forKey: "endOfShabbatOpinion") == nil {
                endShabbat.zman = zmanimCalendar.getTzaisAteretTorah()
            } else if defaults.integer(forKey: "endOfShabbatOpinion") == 2 {
                endShabbat.zman = zmanimCalendar.getTzeitShabbatAmudeiHoraah()
            } else {
                endShabbat.zman = zmanimCalendar.getTzeitShabbatAmudeiHoraahLesserThan40()
            }
        }
        if isForTommorow {
            endShabbat.title += zmanimNames.getMacharString()
        }
        if isForCandLighting {
            endShabbat.title = zmanimNames.getCandleLightingString()
        }
        endShabbat.isNoteworthyZman = true
        endShabbat.desc = isForTommorow ? "" : "Shabbat Ends"
        endShabbat.secondTreatment = .roundLater
        temp.append(endShabbat)
        return temp
    }
    
    private static func addRTZman(list: Array<ZmanListEntry>, zmanimCalendar: ROYZmanimCalendar, jewishCalendar: JewishCalendar, zmanimNames: ZmanimTimeNames, defaults: UserDefaults, useAHZmanim: Bool, isForTommorow: Bool) -> Array<ZmanListEntry> {
        var temp = list
        var rt = ZmanListEntry(title: zmanimNames.getRTString(),
                               zman: useAHZmanim ? zmanimCalendar.getTzais72ZmanisAmudeiHoraahLkulah() : zmanimCalendar.getTzais72Zmanis(),
                               type: .rabbenuTamZman)
        if defaults.bool(forKey: "overrideRTZman") {
            rt.zman = zmanimCalendar.getTzais72Zmanis()
        }
        rt.title += zmanimNames.getRTType(isFixed: rt.zman == zmanimCalendar.getTzais72Minutes())
        if isForTommorow {
            rt.title += zmanimNames.getMacharString()
        }
        rt.title = rt.title.trimmingCharacters(in: .whitespaces)
        rt.desc = isForTommorow ? "" : "Rabbeinu Tam"
        rt.secondTreatment = .roundLater
        rt.isNoteworthyZman = true
        temp.append(rt)
        return temp
    }
    
    private static func getShabbatAndOrChag(defaults: UserDefaults, jewishCalendar: JewishCalendar) -> String {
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
    
    public static func getDemoZmanim(isZmanimInHebrew: Bool, isZmanimEnglishTranslated: Bool, isZmanimAmericanized: Bool) -> Array<ZmanListEntry> {
        let defaults = UserDefaults.getMyUserDefaults()
        var zmanimNames = ZmanimTimeNames(defaults: defaults)
        zmanimNames.mIsZmanimInHebrew = isZmanimInHebrew
        zmanimNames.mIsZmanimEnglishTranslated = isZmanimEnglishTranslated
        zmanimNames.mIsZmanimAmericanized = isZmanimAmericanized
        
        var zmanim = Array<ZmanListEntry>()
        zmanim.append(ZmanListEntry(title: zmanimNames.getAlotString(), zman: nil))
        zmanim.append(ZmanListEntry(title: zmanimNames.getTalitTefilinString(), zman: nil))
        zmanim.append( ZmanListEntry(title: zmanimNames.getHaNetzString() + " (" + zmanimNames.getMishorString() + ")", zman: nil));
        zmanim.append( ZmanListEntry(title: zmanimNames.getShmaMgaString(), zman: nil));
        zmanim.append( ZmanListEntry(title: zmanimNames.getShmaGraString(), zman: nil));
        zmanim.append( ZmanListEntry(title: zmanimNames.getBrachotShmaString(), zman: nil));
        zmanim.append( ZmanListEntry(title: zmanimNames.getChatzotString(), zman: nil));
        zmanim.append( ZmanListEntry(title: zmanimNames.getMinchaGedolaString(), zman: nil));
        zmanim.append( ZmanListEntry(title: zmanimNames.getMinchaKetanaString(), zman: nil));
        zmanim.append( ZmanListEntry(title: zmanimNames.getPlagHaminchaString() + " (" + zmanimNames.getHalachaBerurahString() + ")", zman: nil));
        zmanim.append( ZmanListEntry(title: zmanimNames.getPlagHaminchaString() + " (" + zmanimNames.getYalkutYosefString() + ")", zman: nil));
        zmanim.append( ZmanListEntry(title: zmanimNames.getCandleLightingString() + " (20)", zman: nil));
        zmanim.append( ZmanListEntry(title: zmanimNames.getSunsetString(), zman: nil));
        zmanim.append( ZmanListEntry(title: zmanimNames.getTzaitHacochavimString(), zman: nil));
        zmanim.append( ZmanListEntry(title: zmanimNames.getTzaitHacochavimString() + " " + zmanimNames.getLChumraString(), zman: nil));
        zmanim.append( ZmanListEntry(title: zmanimNames.getTzaitString() + getShabbatAndOrChag(defaults: defaults, jewishCalendar: JewishCalendar()) + zmanimNames.getEndsString(), zman: nil));
        zmanim.append( ZmanListEntry(title: zmanimNames.getRTString() + zmanimNames.getRTType(isFixed: false), zman: nil));
        zmanim.append( ZmanListEntry(title: zmanimNames.getChatzotLaylaString(), zman: nil));
        return zmanim;
    }
}
