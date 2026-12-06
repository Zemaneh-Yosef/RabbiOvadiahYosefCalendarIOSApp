//
//  SiddurViewController.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by User on 9/27/23.
//

import UIKit
import CoreLocation
import KosherSwift
import ROYZmanimKit
import SnackBar
@preconcurrency import WebKit

class SiddurViewController: UIViewController, CLLocationManagerDelegate, WKNavigationDelegate {
    
    let defaults = UserDefaults(suiteName: "group.com.elyjacobi.Rabbi-Ovadiah-Yosef-Calendar") ?? UserDefaults.standard
    var locationManager = CLLocationManager()
    var views: Array<UILabel> = []
    var compassImageView = UIImageView(image: UIImage(named: "compass"))
    let resetCSS = """
    /* Box sizing rules */
    *,
    *::before,
    *::after {
      box-sizing: border-box;
    }
    
    /* Prevent font size inflation */
    html {
      -moz-text-size-adjust: none;
      -webkit-text-size-adjust: none;
      text-size-adjust: none;
    }
    
    /* Remove default margin in favour of better control in authored CSS */
    body, h1, h2, h3, h4, p,
    figure, blockquote, dl, dd {
      margin-block-end: 0;
    }
    
    /* Remove list styles on ul, ol elements with a list role, which suggests default styling will be removed */
    ul[role='list'],
    ol[role='list'] {
      list-style: none;
    }
    
    /* Set core body defaults */
    body {
      min-height: 100vh;
      line-height: 1.5;
      margin: 0;
      text-rendering: geometricPrecision;
    }
    
    /* Set shorter line heights on headings and interactive elements */
    h1, h2, h3, h4,
    button, input, label {
      line-height: 1.1;
    }
    
    /* Balance text wrapping on headings */
    h1, h2,
    h3, h4 {
      text-wrap: balance;
    }
    
    /* A elements that don't have a class get default styles */
    a:not([class]) {
      text-decoration-skip-ink: auto;
      color: currentColor;
    }
    
    /* Make images easier to work with */
    img,
    picture {
      max-width: 100%;
      display: block;
    }
    
    /* Inherit fonts for inputs and buttons */
    input, button,
    textarea, select {
      font-family: inherit;
      font-size: inherit;
    }
    
    /* Make sure textareas without a rows attribute are not tiny */
    textarea:not([rows]) {
      min-height: 10em;
    }
    
    /* Anything that has been anchored to should have extra scroll margin */
    :target {
      scroll-margin-block: 5ex;
    }
    details > summary {
        list-style-type: " ◂";
    }
         
    details[open] > summary {
        list-style-type: " ▾";
    }
    """
    
    public static var hideBackButton = false
    private var idleTimerWasDisabled = false
    @IBAction func back(_ sender: UIButton) {
        super.dismiss(animated: true)
    }
    @IBOutlet weak var back: UIButton!
    @IBOutlet weak var slider: UISlider!
    @IBAction func slider(_ sender: UISlider, forEvent event: UIEvent) {
        defaults.set(sender.value, forKey: "textSize")
        let newSize = sender.value * 10
        // the root font size, not -webkit-text-size-adjust: on the iPad (desktop-class browsing) WebKit ignores the latter
        webView.evaluateJavaScript("document.documentElement.style.setProperty('font-size', '\(newSize)%');")
    }
    @IBOutlet weak var webView: WKWebView!
    @IBAction func justify(_ sender: UIButton) {
        defaults.set(!defaults.bool(forKey: "JustifyText"), forKey: "JustifyText")
        defaults.bool(forKey: "JustifyText") ? sender.setImage(.init(systemName: "text.justify"), for: .normal) : sender.setImage(.init(systemName: "text.alignright"), for: .normal)
        webView.evaluateJavaScript("document.documentElement.style.setProperty('text-align', '\(defaults.bool(forKey: "JustifyText") ? "justify" : "right")');")
    }
    @IBOutlet weak var dropdown: UIButton!
    @IBOutlet weak var justify: UIButton!
    /// Man / woman and minyan / alone switches (like the Android siddur's toolbar icons); each rebuilds the siddur.
    private let womanButton = UIButton(type: .system)
    private let minyanButton = UIButton(type: .system)
    /// Whether the prayer is for the next day ("+1"), kept from the first load since the name is cleaned after it.
    private var isForNextDay: Bool?
    private lazy var switches = UIStackView(arrangedSubviews: [womanButton, minyanButton])
    private var barIsInNavigationBar = false

    override func viewDidLoad() {
        super.viewDidLoad()
        if SiddurViewController.hideBackButton {
            barIsInNavigationBar = true
            back.removeFromSuperview()
            dropdown.removeFromSuperview()
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor).isActive = true
            dropdown.titleLabel?.lineBreakMode = .byTruncatingTail
        }
        addSiddurSwitches()
        loadSiddur()
    }

    private var navigationBarItem: UINavigationItem? {
        var controller: UIViewController = self
        while let parent = controller.parent, !(parent is UINavigationController) {
            controller = parent
        }
        return controller.parent == nil ? nil : controller.navigationItem
    }

    private func addSiddurSwitches() {
        switches.spacing = 4
        switches.translatesAutoresizingMaskIntoConstraints = false
        for button in [womanButton, minyanButton] {
            button.widthAnchor.constraint(equalToConstant: 36).isActive = true
            button.heightAnchor.constraint(equalToConstant: 36).isActive = true
        }
        if !barIsInNavigationBar {
            // at the top, to the right of the prayer's section menu
            view.addSubview(switches)
            let besideMenu = switches.leftAnchor.constraint(equalTo: dropdown.rightAnchor, constant: 8)
            besideMenu.priority = .defaultHigh// a long menu title: stay on screen
            NSLayoutConstraint.activate([
                besideMenu,
                switches.centerYAnchor.constraint(equalTo: dropdown.centerYAnchor),
                switches.rightAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.rightAnchor, constant: -8),
            ])
        }
        womanButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            defaults.set(!defaults.bool(forKey: SiddurMaker.isWomanKey), forKey: SiddurMaker.isWomanKey)
            switchChanged(defaults.bool(forKey: SiddurMaker.isWomanKey) ? "Siddur for a woman" : "Siddur for a man")
        }, for: .touchUpInside)
        minyanButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            defaults.set(!SiddurMaker.isWithMinyan, forKey: SiddurMaker.withMinyanKey)
            switchChanged(SiddurMaker.isWithMinyan ? "Praying with a minyan" : "Praying alone: the parts said only with a minyan are hidden")
        }, for: .touchUpInside)
        updateSwitchIcons()
    }

    private func updateSwitchIcons() {
        let isWoman = defaults.bool(forKey: SiddurMaker.isWomanKey)
        // "figure.stand.dress" is iOS 16+: before it, a plain person
        womanButton.setImage(UIImage(systemName: isWoman ? "figure.stand.dress" : "figure.stand") ?? UIImage(systemName: "person"), for: .normal)
        womanButton.accessibilityLabel = (isWoman ? "Siddur for a woman" : "Siddur for a man").localized()
        let withMinyan = SiddurMaker.isWithMinyan
        minyanButton.setImage(UIImage(systemName: withMinyan ? "person.3.fill" : "person.fill"), for: .normal)
        minyanButton.accessibilityLabel = (withMinyan ? "Praying with a minyan" : "Praying alone: the parts said only with a minyan are hidden").localized()
    }

    /// Saves the choice (already done), says what it is now, and rebuilds the siddur with it.
    private func switchChanged(_ message: String) {
        updateSwitchIcons()
        loadSiddur()
        SnackBar.make(in: view, message: message.localized(), duration: .lengthShort).show()
    }

    private func loadSiddur() {
        var listOfTexts = Array<HighlightString>()
        let zmanimCalendar = ROYZmanim.calendar(geoLocation: GlobalStruct.geoLocation, defaults: UserDefaults.getMyUserDefaults())
        var dropDownTitle: String = ""
        let forNextDay = isForNextDay ?? GlobalStruct.chosenPrayer.contains("+1")
        isForNextDay = forNextDay
        if forNextDay {
            GlobalStruct.jewishCalendar.forward()
        }
        let wasMukafChoma = GlobalStruct.jewishCalendar.getIsMukafChoma()
        let wasSafekMukafChoma = GlobalStruct.jewishCalendar.getIsSafekMukafChoma()
        GlobalStruct.jewishCalendar.setIsMukafChoma(isMukafChoma: defaults.bool(forKey: "isMukafChoma"))
        GlobalStruct.jewishCalendar.setIsSafekMukafChoma(isSafekMukafChoma: defaults.bool(forKey: "isSafekMukafChoma"))
        GlobalStruct.chosenPrayer = GlobalStruct.chosenPrayer.replacingOccurrences(of: "+1", with: "")
        switch GlobalStruct.chosenPrayer {
        case "Selichot":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getSelichotPrayers(isAfterChatzot: zmanimCalendar.isNowAfterHalachicSolarMidnight(defaults: defaults), isAfterSunrise: Date() > zmanimCalendar.getSunrise() ?? Date())
            dropDownTitle = "סליחות"
        case "Shacharit":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getShacharitPrayers()
            dropDownTitle = "שחרית"
        case "Mussaf":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getMusafPrayers()
            dropDownTitle = "מוסף"
        case "Mincha":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getMinchaPrayers()
            dropDownTitle = "מנחה"
        case "Arvit":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getArvitPrayers()
            dropDownTitle = "ערבית"
        case "Sefirat HaOmer":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getSefiratHaOmer()
            dropDownTitle = "ספירת העומר"
        case "Birchat Hamazon":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getBirchatHamazonPrayers()
            dropDownTitle = "ברכת המזון"
        case "Tefilat HaDerech":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getTefilatHaderechPrayer()
            dropDownTitle = "תפלת הדרך"
        case "Birchat Halevana":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getBirchatHalevanaPrayers()
            dropDownTitle = "ברכת הלבנה"
        case "Seder Siyum Masechet":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getSiyumMasechetPrayer(masechtas: GlobalStruct.siyumChoices)
            dropDownTitle = "סדר סיום מסכת"
        case "Tikkun Chatzot (Day)":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getTikkunChatzotPrayers(isForNight: false)
            dropDownTitle = "תיקון חצות"
        case "Tikkun Chatzot":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getTikkunChatzotPrayers(isForNight: true)
            dropDownTitle = "תיקון חצות"
        case "Kriat Shema SheAl Hamita":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getKriatShemaShealHamitaPrayers(isBeforeChatzot: !zmanimCalendar.isNowAfterHalachicSolarMidnight(defaults: defaults))
            dropDownTitle = "ק״ש שעל המיטה"
        case "Birchat MeEyin Shalosh":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getBirchatMeeyinShaloshPrayers(allItems: GlobalStruct.meEyinShaloshChoices)
            dropDownTitle = "ברכת מעין שלוש"
        case "Hadlakat Neirot Chanuka":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getHadlakatNeirotChanukaPrayers()
            dropDownTitle = "הדלקת נרות חנוכה"
        case "Havdala":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getHavdalahPrayers()
            dropDownTitle = "הבדלה"
        case "Tehilim":
            listOfTexts = SiddurMaker(jewishCalendar: GlobalStruct.jewishCalendar).getTehilimPrayers()
            dropDownTitle = "תהלים"
        default:
            listOfTexts = []
        }
        if forNextDay {
            GlobalStruct.jewishCalendar.back()
        }
        GlobalStruct.jewishCalendar.setIsMukafChoma(isMukafChoma: wasMukafChoma)
        GlobalStruct.jewishCalendar.setIsSafekMukafChoma(isSafekMukafChoma: wasSafekMukafChoma)
        listOfTexts = SiddurMaker.forMinyanChoice(listOfTexts)// alone: what needs a minyan is left out
        listOfTexts = appendUnicodeForDuplicates(in: listOfTexts)// to fix the issue of going to the same place for different categories with the same name
        dropdown.setTitle(dropDownTitle, for: .normal)
        dropdown.showsMenuAsPrimaryAction = true
        dropdown.semanticContentAttribute = .forceLeftToRight
        var categories:[UIAction] = []
        
        let fontString = """
        @font-face {
            font-family: "guttman-mantova";
            src: url('Guttman Mantova.ttf') format('truetype');
        }
        
        @font-face {
            font-family: "keren";
            src: url('Guttman Keren.ttf') format('truetype');
        }
        
        @font-face {
            font-family: "taamey";
            src: url('Taamey D.ttf') format('truetype');
        }
        
        @font-face {
            font-family: "spectral_bold";
            src: url('spectral_bold.ttf') format('truetype');
        }
        """
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        if defaults.float(forKey: "textSize") == 0.0 {
            slider.value = 16
            defaults.set(16, forKey: "textSize")
        }
        var catsFound = false
        var fontFamily = ""
        if defaults.string(forKey: "fontName") == nil {
            defaults.set("Guttman Keren", forKey: "fontName")
        }
        switch defaults.string(forKey: "fontName") {
        case "Guttman Keren" :
            fontFamily = "keren"
        case "Taamey D" :
            fontFamily = "taamey"
        default:
            fontFamily = "none"
        }
        
        var webstring = "<!DOCTYPE html><html dir=rtl><body><meta name='viewport' content='width=device-width, initial-scale=1' /><meta name='color-scheme' content='light dark' /><style>:root{overflow-x: hidden; color-scheme: light dark; font-size: \(defaults.float(forKey: "textSize") * 10)%; text-align: \(defaults.bool(forKey: "JustifyText") ? "justify" : "right"); font-family: '\(fontFamily)'; }\(resetCSS)\(fontString)p{padding-top: 0.5rem; padding-right: .4rem; padding-left: .4rem; padding-bottom: 0.5rem; margin: 0;} .firstWord{ float: right; font-size: 1.4em; padding-left: .25em; } @media (prefers-color-scheme: dark) { #menorahLight { display: none; } .highlight { background: #DAA520; color: black; display: block; } details { background: \(UIColor.systemGray4.toHex()); } } @media(prefers-color-scheme: light) { #menorahShadow { display: none; } .highlight { background: #CCE6FF; } details { background: \(UIColor.systemGray4.toHex())} }#compass { transform: rotate(var(--deg, 0deg)); position: absolute; width: 100vw; } .compassContainer { aspect-ratio: 1/1; position: relative; overflow: hidden; } details { margin: 0; margin-bottom: .4rem; padding: .4rem; }</style>"
        for text in listOfTexts {
            let formattedString = text.string.replacingOccurrences(of: "\n", with: "<br>")
            if text.isCompass {
                locationManager.delegate = self
                
                // Start location services to get the true heading.
                locationManager.distanceFilter = 1000
                locationManager.desiredAccuracy = kCLLocationAccuracyKilometer
                locationManager.startUpdatingLocation()
                
                // Start heading updating.
                if CLLocationManager.headingAvailable() {
                    locationManager.headingFilter = 1
                    locationManager.startUpdatingHeading()
                }
                webstring += "<p class='highlight'>" + formattedString + "</p>"
                webstring += "<div class='highlight compassContainer'><img id='compass' src='compass.png' /></div>"
            } else if text.string == "[break here]" {
                webstring += "<hr>"
            } else if text.isCategory {
                catsFound = true
                webstring += "<p id='\(text.string)' style='padding: .25rem; font-family: guttman-mantova; text-align: center;'>" + formattedString + "</p>"
                categories.append(UIAction(title: text.string, identifier: nil, state: .mixed) { _ in
                    self.webView.evaluateJavaScript("document.getElementById('\(text.string)').scrollIntoView()")
                })
            } else if text.isInstruction {
                var p = "<p "
                if text.shouldBeHighlighted {
                    p = p.appending("class='highlight'")
                }
                webstring += p.appending(" style='font-family: spectral_bold; font-size: .75em; text-align: center;'>"
                    .appending(formattedString)
                    .appending("</p>"))
            } else if text.string == "Mussaf is said here, press here to go to Mussaf" || text.string == "מוסף אומרים כאן, לחץ כאן כדי להמשיך למוסף" || text.string == "פתח את סידור ספריה" || text.string == "Open Sefaria Siddur" {
                webstring += "<a href='" + ((text.string == "פתח את סידור ספריה" || text.string == "Open Sefaria Siddur") ? "iosapp://sefaria" : "iosapp://musaf") + "' class='highlight'>" + text.string + "</a>"
            } else if text.shouldBeHighlighted {
                webstring += "<p class='highlight'>" + formattedString + "</p>"
            } else if text.isInfo {
                webstring += formattedString
            } else {
                webstring += "<p>" + formattedString + "</p>"
                if text.isMenorah {
                    webstring += "<img id='menorahLight' src='menora.svg' style='width: 100%;' /><img id='menorahShadow' src='menora-shadow.svg' style='width: 100%;' />"
                }
            }
        }
        dropdown.menu = UIMenu(title: "", options: .displayInline, children: categories)
        if !catsFound {
            dropdown.isEnabled = false
            dropdown.imageView?.isHidden = true
        }
        let baseURL = URL(fileURLWithPath: Bundle.main.bundlePath)
        webView.scrollView.alwaysBounceHorizontal = false
        webView.loadHTMLString(webstring, baseURL: baseURL)
        slider.value = defaults.float(forKey: "textSize")
        defaults.bool(forKey: "JustifyText") ? justify.setImage(.init(systemName: "text.justify"), for: .normal) : justify.setImage(.init(systemName: "text.alignright"), for: .normal)
    }
    
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if GlobalStruct.tehilimToScrollTo != 1 {
            let formatter = HebrewDateFormatter()
            formatter.setHebrewFormat(hebrewFormat: true);
            formatter.setUseGershGershayim(useGershGershayim: false);
            webView.evaluateJavaScript(
                "document.getElementById('\(formatter.formatHebrewNumber(number: GlobalStruct.tehilimToScrollTo) + " / " + String(GlobalStruct.tehilimToScrollTo))').scrollIntoView();"
            )
        }
    }
    
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(.allow)
        let urlAsString = navigationAction.request.url?.absoluteString.lowercased()
        
        if urlAsString?.range(of: "iosapp://musaf") != nil {
            tapFunctionMussaf()
        } else if urlAsString?.range(of: "iosapp://sefaria") != nil {
            tapFunctionSefaria()
        }
    }
    
    // Update scrollbar when view loads
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if barIsInNavigationBar, let item = navigationBarItem {
            item.titleView = dropdown
            item.rightBarButtonItem = UIBarButtonItem(customView: switches)
        }
        updateScrollIndicator()
        if presentedViewController == nil {
            idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
        }
        UIApplication.shared.isIdleTimerDisabled = defaults.bool(forKey: "keepSiddurScreenOn")
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if presentedViewController == nil {
            UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled
        }
    }
    
    // Listen for Dark Mode / Light Mode changes
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            updateScrollIndicator()
        }
    }
    
    // Force the scrollbar color
    private func updateScrollIndicator() {
        if traitCollection.userInterfaceStyle == .dark {
            webView.scrollView.indicatorStyle = .white
        } else {
            webView.scrollView.indicatorStyle = .black // or .default
        }
    }
    
    func tapFunctionMussaf() {
        GlobalStruct.chosenPrayer = "Mussaf"
        super.dismiss(animated: false)
        SiddurViewController.hideBackButton = false
        showFullScreenView("Siddur")
    }
    
    func tapFunctionSefaria() {
        if let url = URL(string: "https://www.sefaria.org/Siddur_Edot_HaMizrach") {
            UIApplication.shared.open(url)
        }
    }
    
    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        
        if newHeading.headingAccuracy < 0 {
            return
        }
        
        // Get the heading(direction) in degrees
        let heading: CLLocationDirection = ((newHeading.trueHeading > 0) ? newHeading.trueHeading : newHeading.magneticHeading) * -1
        webView.evaluateJavaScript("document.documentElement.style.setProperty('--deg', '\(heading)deg');")
        
        //       var strDirection = String()
        //        if(heading > 23 && heading <= 67){
        //            strDirection = "North East";
        //        } else if(heading > 68 && heading <= 112){
        //            strDirection = "East";
        //        } else if(heading > 113 && heading <= 167){
        //            strDirection = "South East";
        //        } else if(heading > 168 && heading <= 202){
        //            strDirection = "South";
        //        } else if(heading > 203 && heading <= 247){
        //            strDirection = "South West";
        //        } else if(heading > 248 && heading <= 293){
        //            strDirection = "West";
        //        } else if(heading > 294 && heading <= 337){
        //            strDirection = "North West";
        //        } else if(heading >= 338 || heading <= 22){
        //            strDirection = "North";
        //        }
    }
    
    func appendUnicodeForDuplicates(in array: Array<HighlightString>) -> Array<HighlightString> {
        var counts = [String: Int]()  // Dictionary to track occurrences
        var result = Array<HighlightString>()
        
        for str in array {
            if !str.isCategory {
                result.append(str)
                continue
            }
            if let count = counts[str.string] {
                counts[str.string] = count + 1  // Increment occurrence count
                let modifiedString = str.string + String(repeating: "\u{200E}", count: count)  // Append an invisible char for each occurrence
                result.append(HighlightString(modifiedString, shouldBeHighlighted: str.shouldBeHighlighted, isCategory: str.isCategory))
            } else {
                counts[str.string] = 1  // First occurrence
                result.append(str)
            }
        }
        
        return result
    }
    
    /*
     // MARK: - Navigation
     
     // In a storyboard-based application, you will often want to do a little preparation before navigation
     override func prepare(for segue: UIStoryboardSegue, sender: Any?) {
     // Get the new view controller using segue.destination.
     // Pass the selected object to the new view controller.
     }
     */
    
}

public extension UIViewController {
    func showFullScreenView(_ identifier: String = "") {
        let storyboard = UIStoryboard(name: "Main", bundle: nil)
        let newViewController = storyboard.instantiateViewController(withIdentifier: identifier)
        newViewController.modalPresentationStyle = .fullScreen
        present(newViewController, animated: true)
    }
}
