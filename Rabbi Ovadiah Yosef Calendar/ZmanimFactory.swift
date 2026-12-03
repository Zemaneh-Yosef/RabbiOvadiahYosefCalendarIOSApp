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
    
    /// The day's zmanim rows. With a ROYZmanimCalendar (ROYZmanim.calendar) the rows follow the website (the maintainers'
    /// choice), except Tzeit L'Chumra / fast ends (20 seasonal minutes in Ohr HaChaim mode) and Rabbeinu Tam, which stay the
    /// app's own; with any other calendar, the app's earlier calculations.
    /// - timeSource: where each weather-dependent time comes from (default: computed here, or on the watch the phone's
    ///   synced table for this place and date); the phone passes a recording one to build the watch's table.
    public static func addZmanim(list:Array<ZmanListEntry>, defaults: UserDefaults, zmanimCalendar: ComprehensiveZmanimCalendar, jewishCalendar: JewishCalendar, add66Misheyakir: Bool = false, isForWeeklyZmanim: Bool = false, timeSource: ZmanimTimeSource? = nil) -> Array<ZmanListEntry> {
        let useAHZmanim = defaults.bool(forKey: "LuachAmudeiHoraah")
        let times = timeSource ?? ZmanimTimeSource.forList(zmanimCalendar, defaults: defaults)
        let isROYCalendar = zmanimCalendar is ROYZmanimCalendar
        var temp = list
        let zmanimNames = ZmanimTimeNames(defaults: defaults)
        let alot = times.time("alot") { useAHZmanim ? zmanimCalendar.getAlosAmudeiHoraah() : zmanimCalendar.getAlos72Zmanis() }
        if jewishCalendar.isRegularTaanis() && jewishCalendar.getYomTovIndex() != JewishCalendar.TISHA_BEAV {
            temp.append(ZmanListEntry(title: zmanimNames.getTaanitString() + zmanimNames.getStartsString(),
                                      zman: alot,
                                      type: .fastStartsNonTishaBavZman,
                                      secondTreatment: .roundEarlier))
        }
        temp.append(ZmanListEntry(title: zmanimNames.getAlotString(),
                                  desc: "Alot Hashachar",
                                  zman: alot,
                                  type: .alotHashacharZman,
                                  secondTreatment: .roundEarlier))
        temp.append(ZmanListEntry(title: zmanimNames.getTalitTefilinString(),
                                  desc: "Talit And Tefilin",
                                  zman: times.time("misheyakir60") { useAHZmanim ? zmanimCalendar.getMisheyakir60AmudeiHoraah() : zmanimCalendar.getMisheyakir60MinutesZmanis() },
                                  type: .misheyakir60Zman,
                                  secondTreatment: .roundLater))
        if add66Misheyakir {
            temp.append(ZmanListEntry(title: zmanimNames.getTalitTefilinString().appending(" (66)"),
                                      zman: times.time("misheyakir66") { useAHZmanim ? zmanimCalendar.getMisheyakir66AmudeiHoraah() : zmanimCalendar.getMisheyakir66MinutesZmanis() },
                                      type: .misheyakir66Zman,
                                      secondTreatment: .roundLater))
        }
        if defaults.bool(forKey: "ShowElevatedSunrise") {
            temp.append(ZmanListEntry(title: "\(zmanimNames.getHaNetzString()) \(zmanimNames.getElevatedString())",
                                      zman: times.time("elevatedSunrise") { zmanimCalendar.getSunrise() },
                                      type: .hanetzZman,
                                      secondTreatment: .roundLater))
        }
        // the sunrise seen over the terrain (ROYZmanimCalendar.getNetz), when there is one; see ZmanimDataSettings.swift
        let visibleSurise = times.time("visibleNetz") { VisibleSunrise.time(for: zmanimCalendar, defaults: defaults) }
        if visibleSurise != nil {
            temp.append(ZmanListEntry(title: zmanimNames.getHaNetzString(),
                                      desc: "Sunrise",
                                      zman: visibleSurise,
                                      type: .hanetzZman,
                                      secondTreatment: .alwaysDisplay,
                                      isVisibleSunriseZman: true))
        } else {
            // without one: the website's fallback (the later of the sea-level and the listed sunrise), labelled mishor as before
            temp.append(ZmanListEntry(title: "\(zmanimNames.getHaNetzString()) (\(zmanimNames.getMishorString()))",
                                      desc: "Sunrise",
                                      zman: times.time("netz") {
                                          if let calendar = zmanimCalendar as? ROYZmanimCalendar {
                                              return calendar.getNetz()?.time
                                          }
                                          return zmanimCalendar.getSeaLevelSunrise()
                                      },
                                      type: .hanetzZman,
                                      secondTreatment: .roundLater))
        }
        if visibleSurise != nil && defaults.bool(forKey: "alwaysShowMishorSunrise") {
            temp.append(ZmanListEntry(title: "\(zmanimNames.getHaNetzString()) (\(zmanimNames.getMishorString()))",
                                      zman: times.time("seaLevelSunrise") { zmanimCalendar.getSeaLevelSunrise() },
                                      type: .hanetzZman,
                                      secondTreatment: .roundLater))
        }
        temp.append(ZmanListEntry(title: zmanimNames.getShmaMgaString(),
                                  desc: "Sof Zman Shma MGA", 
                                  zman: times.time("shmaMGA") { useAHZmanim ? zmanimCalendar.getSofZmanShmaMGA72MinutesZmanisAmudeiHoraah() : zmanimCalendar.getSofZmanShmaMGA72MinutesZmanis() },
                                  type: .sofZmanShmaMGAZman,
                                  secondTreatment: .roundEarlier))
        if (jewishCalendar.isBirkasHachamah()) {
            temp.append(ZmanListEntry(title: zmanimNames.getBirkatHachamaString(),
                                      zman: times.time("shmaGRA") { zmanimCalendar.getSofZmanShmaGRA() },
                                      type: .birkatHachmahZman,
                                      isNoteworthyZman: true,
                                      secondTreatment: .roundEarlier))
        }
        temp.append(ZmanListEntry(title: zmanimNames.getShmaGraString(),
                                  desc: "Sof Zman Shma GRA",
                                  zman: times.time("shmaGRA") { zmanimCalendar.getSofZmanShmaGRA() },
                                  type: .sofZmanShmaGRAZman,
                                  secondTreatment: .roundEarlier))
        if jewishCalendar.getYomTovIndex() == JewishCalendar.EREV_PESACH {
            temp.append(ZmanListEntry(title: zmanimNames.getAchilatChametzString(),
                                      desc: "Achilat Chametz",
                                      zman: times.time("achilatChametz") { useAHZmanim ? zmanimCalendar.getSofZmanAchilatChametzAmudeiHoraah() : zmanimCalendar.getSofZmanTfilaMGA72MinutesZmanis() },
                                      type: .sofZmanAchilatChametzZman,
                                      isNoteworthyZman: true,
                                      secondTreatment: .roundEarlier))
            temp.append(ZmanListEntry(title: zmanimNames.getBrachotShmaString(),
                                      desc: "Sof Zman Tefila",
                                      zman: times.time("brachotShma") { zmanimCalendar.getSofZmanTfilaGRA() },
                                      type: .sofZmanBerachotShmaZman,
                                      secondTreatment: .roundEarlier))
            temp.append(ZmanListEntry(title: zmanimNames.getBiurChametzString(),
                                      desc: "Biur Chametz",
                                      zman: times.time("biurChametz") { useAHZmanim ? zmanimCalendar.getSofZmanBiurChametzMGAAmudeiHoraah() : zmanimCalendar.getSofZmanBiurChametzMGA72MinutesZmanis() },
                                      type: .sofZmanBiurChametzZman,
                                      isNoteworthyZman: true,
                                      secondTreatment: .roundEarlier))
        } else {
            temp.append(ZmanListEntry(title: zmanimNames.getBrachotShmaString(),
                                      desc: "Sof Zman Tefila",
                                      zman: times.time("brachotShma") { zmanimCalendar.getSofZmanTfilaGRA() },
                                      type: .sofZmanBerachotShmaZman,
                                      secondTreatment: .roundEarlier))
        }
        if !isROYCalendar {
            zmanimCalendar.useAstronomicalChatzos = false // a ROYZmanimCalendar keeps the website's astronomical chatzot
        }
        temp.append(ZmanListEntry(title: zmanimNames.getChatzotString(),
                                  desc: "Chatzot",
                                  zman: times.time("chatzot") { zmanimCalendar.getChatzot() },
                                  type: .chatzotZman,
                                  secondTreatment: .roundEarlier))
        temp.append(ZmanListEntry(title: zmanimNames.getMinchaGedolaString(),
                                  desc: "Mincha Gedolah",
                                  zman: times.time("minchaGedola") { zmanimCalendar.getMinchaGedolaGreaterThan30() },
                                  type: .minchaGedolahZman,
                                  secondTreatment: .roundLater))
        temp.append(ZmanListEntry(title: zmanimNames.getMinchaKetanaString(),
                                  desc: "Mincha Ketana",
                                  zman: times.time("minchaKetana") { zmanimCalendar.getMinchaKetanaGRA() },
                                  type: .minchaKetanaZman,
                                  secondTreatment: .roundLater))
        temp.append(ZmanListEntry(title: "\(zmanimNames.getPlagHaminchaString()) (\(zmanimNames.getHalachaBerurahString()))",
                                  desc: "Plag HaMincha Halacha Berurah",
                                  zman: times.time("plagHB") { zmanimCalendar.getPlagHaminchaGRA() },
                                  type: .plagHaminchaHBZman,
                                  secondTreatment: .roundLater))
        temp.append(ZmanListEntry(title: "\(zmanimNames.getPlagHaminchaString()) (\(zmanimNames.getYalkutYosefString()))",
                                  desc: "Plag HaMincha Yalkut Yosef",
                                  zman: times.time("plagYY") { useAHZmanim ? zmanimCalendar.getPlagHaminchaYalkutYosefAmudeiHoraah() : zmanimCalendar.getPlagHaminchaYalkutYosef() },
                                  type: .plagHaminchaYYZman,
                                  secondTreatment: .roundLater))
        if (jewishCalendar.hasCandleLighting() && !jewishCalendar.isAssurBemelacha()) || jewishCalendar.getDayOfWeek() == 6 {
            let offset = candleLightingOffset(defaults: defaults)
            zmanimCalendar.candleLightingOffset = Double(offset)
            temp.append(ZmanListEntry(title: "\(zmanimNames.getCandleLightingString()) (\(offset))",
                                      desc: "Candle Lighting",
                                      zman: times.time("candleLighting") { zmanimCalendar.getCandleLightingBasedOnSettings() },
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
                                                  times: times,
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
                                         times: times,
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
        let sunset = times.time("sunset") { zmanimCalendar.getShkiyaOrSunsetBasedOnElevationSetting() }
        if jewishCalendar.tomorrow().isTishaBav() {
            temp.append(ZmanListEntry(title: zmanimNames.getTaanitString() + zmanimNames.getStartsString(),
                                      zman: sunset,
                                      type: .fastStartsTishaBavZman,
                                      secondTreatment: .roundEarlier))
        }
        temp.append(ZmanListEntry(title: zmanimNames.getSunsetString(),
                                  desc: "Sunset",
                                  zman: sunset,
                                  type: .sunsetZman,
                                  secondTreatment: .roundEarlier))
        temp.append(ZmanListEntry(title: zmanimNames.getTzaitHacochavimString(),
                                  desc: "Tzeit Hacochavim",
                                  zman: times.time("tzeit") { useAHZmanim ? zmanimCalendar.getTzaisAmudeiHoraah() : zmanimCalendar.getTzais13Point5MinutesZmanis() },
                                  type: .tzetHakokhavimZman,
                                  secondTreatment: .roundLater))
        // the app's own (not the website's): 20 seasonal minutes in Ohr HaChaim mode
        let tzeitLChumra = times.time("tzeitLChumra") { useAHZmanim ? zmanimCalendar.getTzaisAmudeiHoraahLChumra() : zmanimCalendar.getTzeit20MinutesZmanit() }
        temp.append(ZmanListEntry(title: "\(zmanimNames.getTzaitHacochavimString()) \(zmanimNames.getLChumraString())",
                                  desc: "Tzeit Hacochavim (Stringent)",
                                  zman: tzeitLChumra,
                                  type: .tzetHakokhavimLChumraZman,
                                  secondTreatment: .roundLater))
        if (jewishCalendar.hasCandleLighting() && jewishCalendar.isAssurBemelacha()) && jewishCalendar.getDayOfWeek() != 6 {
            if jewishCalendar.getDayOfWeek() == 7 {
                temp = addShabbatEndsZman(list: temp,
                                          times: times,
                                          zmanimCalendar: zmanimCalendar,
                                          jewishCalendar: jewishCalendar,
                                          zmanimNames: zmanimNames,
                                          defaults: defaults,
                                          useAHZmanim: useAHZmanim,
                                          isForCandLighting: true,
                                          isForTommorow: false)
            } else {// just yom tov
                temp.append(ZmanListEntry(title: zmanimNames.getCandleLightingString(),
                                          zman: tzeitLChumra,
                                          type: .candlelightingZman,
                                          isNoteworthyZman: true,
                                          secondTreatment: .roundLater))
            }
        }
        if jewishCalendar.isRegularTaanis() {
            temp.append(ZmanListEntry(title: zmanimNames.getTzaitString() + zmanimNames.getTaanitString() + zmanimNames.getEndsString(),
                                      desc: "Fast Ends",
                                      zman: tzeitLChumra,
                                      type: .fastEndsZman,
                                      isNoteworthyZman: true,
                                      secondTreatment: .roundLater))
        }
        if jewishCalendar.isAssurBemelacha() && !jewishCalendar.hasCandleLighting() {
            temp = addShabbatEndsZman(list: temp,
                                      times: times,
                                      zmanimCalendar: zmanimCalendar,
                                      jewishCalendar: jewishCalendar,
                                      zmanimNames: zmanimNames,
                                      defaults: defaults,
                                      useAHZmanim: useAHZmanim,
                                      isForCandLighting: false,
                                      isForTommorow: false)
            temp = addRTZman(list: temp,
                             times: times,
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
                             times: times,
                             zmanimCalendar: zmanimCalendar,
                             jewishCalendar: jewishCalendar,
                             zmanimNames: zmanimNames,
                             defaults: defaults,
                             useAHZmanim: useAHZmanim,
                             isForTommorow: false)
        } else if defaults.bool(forKey: "alwaysShowRT") {
            if !(jewishCalendar.isAssurBemelacha() && !jewishCalendar.hasCandleLighting()) {
                temp = addRTZman(list: temp,
                                 times: times,
                                 zmanimCalendar: zmanimCalendar,
                                 jewishCalendar: jewishCalendar,
                                 zmanimNames: zmanimNames,
                                 defaults: defaults,
                                 useAHZmanim: useAHZmanim,
                                 isForTommorow: false)
            }
        }
        temp.append(ZmanListEntry(title: zmanimNames.getChatzotLaylaString(),
                                  desc: "Chatzot Layla",
                                  zman: times.time("chatzotLayla") { zmanimCalendar.getSolarMidnightIfSunTransitNil() },
                                  type: .chatzotLaylaZman,
                                  secondTreatment: .roundLater))
        return temp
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
    
    /// Shabbat / Chag ends. getTzeitShabbatAmudeiHoraah is the website's (haze-moved) on a ROYZmanimCalendar (Extensions.swift).
    private static func addShabbatEndsZman(list: Array<ZmanListEntry>, times: ZmanimTimeSource, zmanimCalendar: ComprehensiveZmanimCalendar, jewishCalendar: JewishCalendar, zmanimNames: ZmanimTimeNames, defaults: UserDefaults, useAHZmanim: Bool, isForCandLighting: Bool, isForTommorow: Bool) -> Array<ZmanListEntry> {
        var temp = list
        zmanimCalendar.ateretTorahSunsetOffset = Double(shabbatOffset(defaults: defaults))
        let zman = times.time(isForTommorow ? "shabbatEndsTomorrow" : "shabbatEnds") { () -> Date? in
            if defaults.bool(forKey: "overrideAHEndShabbatTime") {// if user wants to override
                if defaults.integer(forKey: "endOfShabbatOpinion") == 1 || defaults.object(forKey: "endOfShabbatOpinion") == nil {
                    return zmanimCalendar.getTzaisAteretTorah()
                } else if defaults.integer(forKey: "endOfShabbatOpinion") == 2 {
                    return zmanimCalendar.getTzeitShabbatAmudeiHoraah()
                } else {
                    return zmanimCalendar.getTzeitShabbatAmudeiHoraahLesserThan40()
                }
            }
            return useAHZmanim ? zmanimCalendar.getTzeitShabbatAmudeiHoraah() : zmanimCalendar.getTzaisAteretTorah()
        }
        var endShabbat = ZmanListEntry(title: zmanimNames.getTzaitString() + getShabbatAndOrChag(defaults: defaults, jewishCalendar: jewishCalendar) + zmanimNames.getEndsString(),
                                       zman: zman,
                                       type: isForCandLighting ? .candlelightingZman : .shabbatChagEndsZman)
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
    
    /// Rabbeinu Tam: the app's own (72 seasonal minutes in Ohr HaChaim mode), not the website's.
    private static func addRTZman(list: Array<ZmanListEntry>, times: ZmanimTimeSource, zmanimCalendar: ComprehensiveZmanimCalendar, jewishCalendar: JewishCalendar, zmanimNames: ZmanimTimeNames, defaults: UserDefaults, useAHZmanim: Bool, isForTommorow: Bool) -> Array<ZmanListEntry> {
        var temp = list
        let suffix = isForTommorow ? "Tomorrow" : ""
        var rt = ZmanListEntry(title: zmanimNames.getRTString(),
                               zman: times.time("rt" + suffix) {
                                   if defaults.bool(forKey: "overrideRTZman") {
                                       return zmanimCalendar.getTzais72Zmanis()
                                   }
                                   return useAHZmanim ? zmanimCalendar.getTzais72ZmanisAmudeiHoraahLkulah() : zmanimCalendar.getTzais72Zmanis()
                               },
                               type: .rabbenuTamZman)
        rt.title += zmanimNames.getRTType(isFixed: rt.zman == times.time("rtFixed" + suffix) { zmanimCalendar.getTzais72Minutes() })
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
