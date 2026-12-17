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

    /// The card that shows, the first time the siddur opens, that pinching changes the text size (as Android's "siddurPinchHintShown")
    private static let pinchHintShownKey = "siddurPinchHintShown"
    private var pinchHint: SiddurPinchHintView?

    /// The rows' text laid out ahead of time, in the background, so a row that comes on screen only shows its layout
    private let layouts = SiddurLayoutCache()
    private let layoutQueue = DispatchQueue(label: "siddur.layouts", qos: .utility)
    private var laidOutWidth: CGFloat = 0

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
        layouts.removeAll()
        tableView.reloadData()
        layOutRowsAhead()
    }

    // MARK: The rows

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: SiddurRowCell.reuseIdentifier, for: indexPath) as! SiddurRowCell
        let row = rows[indexPath.row]
        let key = layoutKey(indexPath.row)
        cell.configure(row: row, textSize: textSize, fontPreference: fontPreference, isExpanded: expandedRows.contains(indexPath.row),
                       layout: key.flatMap { layouts[$0] }, onLayout: key.map { key in { [layouts] in layouts[key] = $0 } })
        cell.onTap = { [weak self] in self?.tapped(indexPath.row) }
        return cell
    }

    /// A row laid out ahead of time gives its height, so the list (and its scroll bar and jumps) knows it before the row is shown
    func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        guard !rows[indexPath.row].isMenorah, let key = layoutKey(indexPath.row), let layout = layouts[key] else { return 200 }
        return layout.height
    }

    // MARK: Laying the rows out ahead of time

    /// What a row's layout is kept by, or nil for a row that isn't laid out ahead (a separator, the compass, a Torah song).
    private func layoutKey(_ index: Int) -> SiddurLayoutCache.Key? {
        guard SiddurViewController.isLaidOutAhead(rows[index]) else { return nil }
        return .init(row: index, textSize: textSize, width: tableView.bounds.width, isExpanded: expandedRows.contains(index))
    }

    private static func isLaidOutAhead(_ row: HighlightString) -> Bool {
        let isSong = row.torahSong != .none && !row.isInfo && row.bigWordsStart > 0
        return !row.isCompass && !isSong && row.string != "[break here]"
    }

    /// Lays out in the background every row not laid out yet for this size and width: those from the screen down first, then those above.
    /// It starts over (dropping the layouts made for other sizes) whenever the size or the width changes.
    private func layOutRowsAhead() {
        let width = tableView.bounds.width
        guard width > 0, !rows.isEmpty else { return }
        laidOutWidth = width
        let round = layouts.startRound(keeping: textSize, width: width)
        let rows = self.rows
        let textSize = self.textSize
        let font = fontPreference
        let expanded = expandedRows
        let insets = SiddurTextStyle.insets(textSize: textSize)
        let first = min(tableView.indexPathsForVisibleRows?.first?.row ?? 0, rows.count - 1)
        let order = Array(first..<rows.count) + Array((0..<first).reversed())
        layoutQueue.async { [layouts] in
            for index in order {
                guard layouts.isCurrent(round) else { return }
                let row = rows[index]
                guard SiddurViewController.isLaidOutAhead(row) else { continue }
                let key = SiddurLayoutCache.Key(row: index, textSize: textSize, width: width, isExpanded: expanded.contains(index))
                guard layouts[key] == nil else { continue }
                let (text, isRtl) = SiddurTextStyle.attributedText(for: row, textSize: textSize, preference: font, isExpanded: key.isExpanded)
                layouts[key] = SiddurTextLayout.make(text: text, bigWordCount: row.isInfo ? 0 : row.bigWordsStart, isRtl: isRtl, width: width, insets: insets)
            }
        }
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
        if tableView.bounds.width != laidOutWidth {
            layOutRowsAhead()
        }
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
            hidePinchHint()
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
            layOutRowsAhead()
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
        layOutRowsAhead()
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
        showPinchHintTheFirstTime()
    }

    // MARK: The pinch hint

    /// The first time a prayer opens: a card in the middle with two fingertips spreading apart and together, over a line saying what
    /// pinching does. It fades after 5 seconds, or when the user pinches or taps it.
    private func showPinchHintTheFirstTime() {
        guard pinchHint == nil, !defaults.bool(forKey: SiddurViewController.pinchHintShownKey) else { return }
        defaults.set(true, forKey: SiddurViewController.pinchHintShownKey)
        let hint = SiddurPinchHintView()
        hint.translatesAutoresizingMaskIntoConstraints = false
        hint.alpha = 0
        hint.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(hidePinchHint)))
        view.addSubview(hint)
        NSLayoutConstraint.activate([
            hint.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            hint.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            hint.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -64),
            hint.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])
        pinchHint = hint
        UIView.animate(withDuration: 0.25) { hint.alpha = 1 }
        hint.startAnimating()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.hidePinchHint() }
    }

    @objc private func hidePinchHint() {
        guard let hint = pinchHint else { return }
        pinchHint = nil
        UIView.animate(withDuration: 0.25, animations: { hint.alpha = 0 }, completion: { _ in hint.removeFromSuperview() })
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

/// Two fingertips spreading apart and coming back together along a diagonal, over a line saying what pinching does (Android's
/// PinchHint): a 140-point drawing in the tint colour on a rounded card.
private final class SiddurPinchHintView: UIView {
    private let drawing = UIView()
    private let track = CAShapeLayer()
    private let fingertips = [CAShapeLayer(), CAShapeLayer()]
    private let halos = [CAShapeLayer(), CAShapeLayer()]
    private let label = UILabel()
    private let size: CGFloat = 140
    private let near: CGFloat = 18
    private let far: CGFloat = 52
    private let along = CGPoint(x: 0.7071, y: -0.7071)// the diagonal a thumb and finger pinch along

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 28
        isAccessibilityElement = true
        accessibilityTraits = .button
        label.text = "Pinch with two fingers to make the text bigger or smaller".localized()
        accessibilityLabel = label.text
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.textAlignment = .center
        label.numberOfLines = 0
        let stack = UIStackView(arrangedSubviews: [drawing, label])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            drawing.widthAnchor.constraint(equalToConstant: size),
            drawing.heightAnchor.constraint(equalToConstant: size),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
        ])
        let center = CGPoint(x: size / 2, y: size / 2)
        let line = UIBezierPath()
        line.move(to: point(center, -far))
        line.addLine(to: point(center, far))
        track.path = line.cgPath
        track.lineWidth = 3
        drawing.layer.addSublayer(track)
        for (halo, tip) in zip(halos, fingertips) {
            halo.path = UIBezierPath(ovalIn: CGRect(x: -13 * 1.7, y: -13 * 1.7, width: 26 * 1.7, height: 26 * 1.7)).cgPath
            tip.path = UIBezierPath(ovalIn: CGRect(x: -13, y: -13, width: 26, height: 26)).cgPath
            drawing.layer.addSublayer(halo)
            drawing.layer.addSublayer(tip)
        }
        updateColors()
        placeFingertips(distance: near)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func point(_ center: CGPoint, _ distance: CGFloat) -> CGPoint {
        CGPoint(x: center.x + along.x * distance, y: center.y + along.y * distance)
    }

    private func placeFingertips(distance: CGFloat) {
        let center = CGPoint(x: size / 2, y: size / 2)
        for (i, side) in [CGFloat(1), -1].enumerated() {
            halos[i].position = point(center, distance * side)
            fingertips[i].position = point(center, distance * side)
        }
    }

    private func updateColors() {
        let finger = tintColor.resolvedColor(with: traitCollection)
        track.strokeColor = finger.withAlphaComponent(0.2).cgColor
        for (halo, tip) in zip(halos, fingertips) {
            halo.fillColor = finger.withAlphaComponent(0.25).cgColor
            tip.fillColor = finger.cgColor
        }
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        updateColors()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateColors()
    }

    /// Apart in 0.9 s after a 0.15 s pause, then back together, over and over (Android: tween(900, delay 150), reversed)
    func startAnimating() {
        let center = CGPoint(x: size / 2, y: size / 2)
        for (i, side) in [CGFloat(1), -1].enumerated() {
            for layer in [halos[i], fingertips[i]] {
                let move = CABasicAnimation(keyPath: "position")
                move.fromValue = NSValue(cgPoint: point(center, near * side))
                move.toValue = NSValue(cgPoint: point(center, far * side))
                move.duration = 0.9
                move.beginTime = 0.15
                move.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)// FastOutSlowIn
                move.fillMode = .both
                let cycle = CAAnimationGroup()
                cycle.animations = [move]
                cycle.duration = 1.05
                cycle.autoreverses = true
                cycle.repeatCount = .infinity
                layer.add(cycle, forKey: "pinch")
            }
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

/// Rows of the siddur laid out ahead of time, kept by the row and what they were laid out for. Used from the main thread and the
/// background thread that lays the rows out.
final class SiddurLayoutCache {
    struct Key: Hashable {
        let row: Int
        let textSize: CGFloat
        let width: CGFloat
        let isExpanded: Bool
    }

    private var layouts: [Key: SiddurTextLayout] = [:]
    private var round = 0
    private let lock = NSLock()

    subscript(key: Key) -> SiddurTextLayout? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return layouts[key]
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            layouts[key] = newValue
        }
    }

    /// Starts a new round of laying out, which ends the one before, and drops the layouts made for another size or width.
    func startRound(keeping textSize: CGFloat, width: CGFloat) -> Int {
        lock.lock()
        defer { lock.unlock() }
        round += 1
        layouts = layouts.filter { $0.key.textSize == textSize && $0.key.width == width }
        return round
    }

    func isCurrent(_ round: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return round == self.round
    }

    /// For another prayer: ends the round under way too
    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        round += 1
        layouts = [:]
    }
}
