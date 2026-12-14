//
//  SiddurViewController.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by User on 9/27/23.
//

import UIKit
import KosherSwift
import ROYZmanimKit
import SnackBar

/// The siddur, as the Android siddur's SiddurScreen: the prayer's rows in a list, a menu of its sections, the man / woman and minyan
/// switches, and pinching to change the text size.
class SiddurViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UIGestureRecognizerDelegate {

    let defaults = UserDefaults(suiteName: "group.com.elyjacobi.Rabbi-Ovadiah-Yosef-Calendar") ?? UserDefaults.standard

    public static var hideBackButton = false
    private var idleTimerWasDisabled = false
    @IBAction func back(_ sender: UIButton) {
        super.dismiss(animated: true)
    }
    @IBOutlet weak var back: UIButton!
    @IBOutlet weak var tableView: UITableView!
    @IBOutlet var dropdown: UIButton!
    /// Man / woman and minyan / alone switches (like the Android siddur's toolbar icons); each rebuilds the siddur.
    private let womanButton = UIButton(type: .system)
    private let minyanButton = UIButton(type: .system)
    /// Whether the prayer is for the next day ("+1"), kept from the first load since the name is cleaned after it.
    private var isForNextDay: Bool?
    private lazy var switches = UIStackView(arrangedSubviews: [womanButton, minyanButton])
    private var barIsInNavigationBar = false

    /// The prayer's rows, and the info rows that were tapped open (or, for inverse info, closed)
    private var rows: [HighlightString] = []
    private var expandedRows: Set<Int> = []
    private var fontPreference: String?

    /// The text size, saved apart from the old slider's "textSize" (see loadTextSize)
    private static let textSizeKey = "siddurTextSize"
    private var textSize = SiddurTextStyle.defaultTextSize
    private var scrollsToTehilim = true

    override func viewDidLoad() {
        super.viewDidLoad()
        if SiddurViewController.hideBackButton {
            barIsInNavigationBar = true
            back.removeFromSuperview()
            dropdown.removeFromSuperview()
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor).isActive = true
            dropdown.titleLabel?.lineBreakMode = .byTruncatingTail
        }
        loadTextSize()
        setUpTable()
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

    private func setUpTable() {
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(SiddurRowCell.self, forCellReuseIdentifier: SiddurRowCell.reuseIdentifier)
        tableView.separatorStyle = .none
        tableView.backgroundColor = .systemBackground
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 200
        tableView.allowsSelection = false
        tableView.contentInsetAdjustmentBehavior = .automatic
        // Pinch to change the text size, around the point between the fingers; one finger still scrolls
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        pinch.delegate = self
        tableView.addGestureRecognizer(pinch)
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
        rows = SiddurMaker.forMinyanChoice(listOfTexts)// alone: what needs a minyan is left out
        expandedRows = []
        fontPreference = defaults.string(forKey: "fontName")
        dropdown.setTitle(dropDownTitle, for: .normal)
        dropdown.showsMenuAsPrimaryAction = true
        dropdown.semanticContentAttribute = .forceLeftToRight
        let categories = rows.indices.filter { rows[$0].isCategory }.map { index in
            UIAction(title: rows[index].string) { [weak self] _ in
                self?.tableView.scrollToRow(at: IndexPath(row: index, section: 0), at: .top, animated: true)
            }
        }
        dropdown.menu = UIMenu(title: "", options: .displayInline, children: categories)
        dropdown.isEnabled = !categories.isEmpty
        dropdown.imageView?.isHidden = categories.isEmpty
        tableView.reloadData()
    }

    // MARK: The rows

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: SiddurRowCell.reuseIdentifier, for: indexPath) as! SiddurRowCell
        let row = rows[indexPath.row]
        cell.configure(row: row, textSize: textSize, fontPreference: fontPreference, isExpanded: expandedRows.contains(indexPath.row))
        cell.onTap = { [weak self] in self?.tapped(indexPath.row) }
        return cell
    }

    /// Tapping a row: an info row opens or closes, and the Mussaf and Sefaria rows go there.
    private func tapped(_ index: Int) {
        let row = rows[index]
        if row.isInfo {
            if expandedRows.remove(index) == nil {
                expandedRows.insert(index)
            }
            UIView.performWithoutAnimation {
                tableView.reloadRows(at: [IndexPath(row: index, section: 0)], with: .none)
            }
        } else if row.string == "Mussaf is said here, press here to go to Mussaf" || row.string == "מוסף אומרים כאן, לחץ כאן כדי להמשיך למוסף" {
            tapFunctionMussaf()
        } else if row.string == "פתח את סידור ספריה" || row.string == "Open Sefaria Siddur" {
            tapFunctionSefaria()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The chapter of Tehilim chosen before opening the siddur
        if scrollsToTehilim && !rows.isEmpty {
            scrollsToTehilim = false
            guard GlobalStruct.tehilimToScrollTo != 1 else { return }
            let formatter = HebrewDateFormatter()
            formatter.setHebrewFormat(hebrewFormat: true)
            formatter.setUseGershGershayim(useGershGershayim: false)
            let title = formatter.formatHebrewNumber(number: GlobalStruct.tehilimToScrollTo) + " / " + String(GlobalStruct.tehilimToScrollTo)
            if let index = rows.firstIndex(where: { $0.isCategory && $0.string == title }) {
                DispatchQueue.main.async {
                    self.tableView.scrollToRow(at: IndexPath(row: index, section: 0), at: .top, animated: false)
                }
            }
        }
    }

    // MARK: The text size

    /// The text size: the old slider's value (10 to 50, 16 by default, shown as 1.6 times it) is carried over the first time, so 16
    /// becomes the new default of 24.
    private func loadTextSize() {
        if defaults.object(forKey: SiddurViewController.textSizeKey) == nil {
            let old = CGFloat(defaults.float(forKey: "textSize"))
            let migrated = old > 0 ? old * 1.5 : SiddurTextStyle.defaultTextSize
            defaults.set(Float(min(max(migrated, SiddurTextStyle.textSizes.lowerBound), SiddurTextStyle.textSizes.upperBound)), forKey: SiddurViewController.textSizeKey)
        }
        textSize = CGFloat(defaults.float(forKey: SiddurViewController.textSizeKey))
    }

    private func saveTextSize() {
        defaults.set(Float(textSize), forKey: SiddurViewController.textSizeKey)
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            // two fingers change the size, they don't scroll too
            tableView.panGestureRecognizer.isEnabled = false
        case .changed:
            resize(to: textSize * gesture.scale, focalY: gesture.location(in: tableView).y - tableView.contentOffset.y)
            gesture.scale = 1
        case .ended, .cancelled, .failed:
            tableView.panGestureRecognizer.isEnabled = true
            saveTextSize()
        default:
            break
        }
    }

    /**
     * Changing the text size keeps the text at [focalY] (points from the top of the list's frame) where it is: the row there stays at the
     * same point under it, as a fraction of the row, while the text reflows around it.
     */
    private func resize(to newSize: CGFloat, focalY: CGFloat) {
        let size = min(max(newSize, SiddurTextStyle.textSizes.lowerBound), SiddurTextStyle.textSizes.upperBound)
        guard size != textSize, !rows.isEmpty else { return }
        let point = focalY + tableView.contentOffset.y
        guard let indexPath = tableView.indexPathForRow(at: CGPoint(x: 1, y: point)) ?? tableView.indexPathsForVisibleRows?.first else {
            textSize = size
            tableView.reloadData()
            return
        }
        let before = tableView.rectForRow(at: indexPath)
        let fraction = before.height > 0 ? min(max((point - before.minY) / before.height, 0), 1) : 0
        textSize = size
        tableView.reloadData()
        // Twice: placing the row lays out the rows around it, whose heights were only estimated, which can move it again
        for _ in 0..<2 {
            tableView.layoutIfNeeded()
            let after = tableView.rectForRow(at: indexPath)
            let top = -tableView.adjustedContentInset.top
            let bottom = max(top, tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height)
            let target = min(max(after.minY + fraction * after.height - focalY, top), bottom)
            if abs(target - tableView.contentOffset.y) < 1 { break }
            tableView.contentOffset.y = target
        }
    }

    /// A step of the text size from the keyboard: the text at the top of the screen stays where it is
    private func stepTextSize(_ newSize: CGFloat) {
        resize(to: newSize, focalY: tableView.adjustedContentInset.top)
        saveTextSize()
    }

    override var canBecomeFirstResponder: Bool { true }

    // Cmd + / Cmd - / Cmd 0 change the text size, as zooming does elsewhere
    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(title: "Bigger Text".localized(), action: #selector(biggerText), input: "+", modifierFlags: .command),
            UIKeyCommand(action: #selector(biggerText), input: "=", modifierFlags: .command),
            UIKeyCommand(title: "Smaller Text".localized(), action: #selector(smallerText), input: "-", modifierFlags: .command),
            UIKeyCommand(title: "Actual Size".localized(), action: #selector(defaultText), input: "0", modifierFlags: .command),
        ]
    }

    @objc private func biggerText() { stepTextSize(textSize * SiddurTextStyle.textStep) }
    @objc private func smallerText() { stepTextSize(textSize / SiddurTextStyle.textStep) }
    @objc private func defaultText() { stepTextSize(SiddurTextStyle.defaultTextSize) }

    // MARK: Appearing

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if barIsInNavigationBar, let item = navigationBarItem {
            item.titleView = dropdown
            item.rightBarButtonItem = UIBarButtonItem(customView: switches)
        }
        if presentedViewController == nil {
            idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
        }
        UIApplication.shared.isIdleTimerDisabled = defaults.bool(forKey: "keepSiddurScreenOn")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if presentedViewController == nil {
            UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled
        }
    }

    func tapFunctionMussaf() {
        GlobalStruct.chosenPrayer = "Mussaf"
        super.dismiss(animated: false)
        SiddurViewController.hideBackButton = false
        showFullScreenView("Siddur")
    }

    func tapFunctionSefaria() {
        if let url = URL(string: "https://www.sefaria.org/Siddur_Edot_HaMizrach?tab=contents") {
            UIApplication.shared.open(url)
        }
    }
}

public extension UIViewController {
    func showFullScreenView(_ identifier: String = "") {
        let storyboard = UIStoryboard(name: "Main", bundle: nil)
        let newViewController = storyboard.instantiateViewController(withIdentifier: identifier)
        newViewController.modalPresentationStyle = .fullScreen
        present(newViewController, animated: true)
    }
}
