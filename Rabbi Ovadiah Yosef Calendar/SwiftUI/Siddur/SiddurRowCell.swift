//
//  SiddurRowCell.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  A row of the siddur, as the Android siddur's SiddurRow: its text (with big first words, or a Torah song in its scroll layout), a
//  separator line, the menorah under its text, or the compass.
//

import UIKit
import CoreLocation

final class SiddurRowCell: UITableViewCell {

    static let reuseIdentifier = "SiddurRow"

    private enum Kind {
        case text
        case separator
        case compass
    }

    let textView = SiddurTextView()
    private let separator = UIView()
    private let menorah = UIImageView(image: UIImage(named: "menorah"))
    private var compass: SiddurCompassView?
    private var kind = Kind.text
    private var showsMenorah = false
    private var textSize = SiddurTextStyle.defaultTextSize
    /// The row's text before any Torah-song layout, to lay the song out again at another width
    private var resolvedText = NSAttributedString()
    private var bigWordCount = 0
    private var isRtl = true
    private var torahSong = HighlightString.TorahSong.none
    /// The width the song's layout was made for, and the layout's own width (nil: shown as a paragraph)
    private var songLaidOutFor: CGFloat = -1
    private var songWidth: CGFloat?

    /// What tapping the row does (opening an info row, going to Mussaf, ...)
    var onTap: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.addSubview(textView)
        contentView.addSubview(separator)
        separator.backgroundColor = .label
        menorah.contentMode = .scaleAspectFit
        menorah.isAccessibilityElement = true
        menorah.accessibilityLabel = "Menorah"
        contentView.addSubview(menorah)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        contentView.addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func tapped() {
        // a tap that ends a selection only ends it
        if textView.selectedRange.length == 0 {
            onTap?()
        }
    }

    /// Shows [row]. [layout] is the row's text laid out ahead of time, if it was; [onLayout] gets each layout the row makes itself.
    func configure(row: HighlightString, textSize: CGFloat, fontPreference: String?, isExpanded: Bool,
                   layout: SiddurTextLayout? = nil, onLayout: ((SiddurTextLayout) -> Void)? = nil) {
        self.textSize = textSize
        onTap = nil
        if row.isCompass {
            kind = .compass
        } else if row.string == "[break here]" {
            kind = .separator
        } else {
            kind = .text
        }
        textView.isHidden = kind != .text
        separator.isHidden = kind != .separator
        showsMenorah = kind == .text && row.isMenorah
        menorah.isHidden = !showsMenorah
        if kind == .compass {
            if compass == nil {
                let view = SiddurCompassView()
                contentView.addSubview(view)
                compass = view
            }
            compass?.instructions = row.string
        }
        compass?.isHidden = kind != .compass
        if kind == .text && row.isInfo {
            contentView.backgroundColor = SiddurTextStyle.infoBackground
        } else if kind == .text && row.shouldBeHighlighted {
            contentView.backgroundColor = SiddurTextStyle.highlightBackground
        } else {
            contentView.backgroundColor = .clear
        }
        guard kind == .text else { return }
        let (text, isRtl) = SiddurTextStyle.attributedText(for: row, textSize: textSize, preference: fontPreference, isExpanded: isExpanded)
        resolvedText = text
        bigWordCount = row.isInfo ? 0 : row.bigWordsStart
        self.isRtl = isRtl
        torahSong = bigWordCount > 0 ? row.torahSong : .none
        songLaidOutFor = -1
        songWidth = nil
        textView.textContainerInset = SiddurTextStyle.insets(textSize: textSize)
        textView.onLayout = torahSong == .none ? onLayout : nil
        textView.set(text: text, bigWordCount: bigWordCount, isRtl: isRtl, layout: torahSong == .none ? layout : nil)
        textView.accessibilityTraits = row.isCategory ? .header : .staticText
        setNeedsLayout()
    }

    /// Lays the Torah song out for [width], as a scroll when it fits and as a paragraph when it doesn't.
    private func prepareSong(width: CGFloat) {
        guard torahSong != .none, width != songLaidOutFor else { return }
        songLaidOutFor = width
        let insets = SiddurTextStyle.insets(textSize: textSize)
        if let song = TorahSongLayouter.layout(text: resolvedText, song: torahSong, bigWordCount: bigWordCount, maxWidth: width - insets.left - insets.right) {
            songWidth = song.width + insets.left + insets.right
            textView.set(text: song.text, bigWordCount: 0, isRtl: isRtl)
        } else {
            songWidth = nil
            textView.set(text: resolvedText, bigWordCount: bigWordCount, isRtl: isRtl)
        }
    }

    private func textFrameWidth(_ width: CGFloat) -> CGFloat {
        prepareSong(width: width)
        return min(width, songWidth ?? width)
    }

    private func menorahHeight(_ width: CGFloat) -> CGFloat {
        guard showsMenorah, let image = menorah.image, image.size.width > 0 else { return 0 }
        let shown = min(image.size.width, width - 16)
        return (shown * image.size.height / image.size.width).rounded(.up) + 16
    }

    /// The row's height at [width]
    func height(forWidth width: CGFloat) -> CGFloat {
        switch kind {
        case .separator:
            return 17
        case .compass:
            return compass?.height(forWidth: width) ?? 0
        case .text:
            return textView.height(forWidth: textFrameWidth(width)) + menorahHeight(width)
        }
    }

    override func systemLayoutSizeFitting(_ targetSize: CGSize, withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority, verticalFittingPriority: UILayoutPriority) -> CGSize {
        CGSize(width: targetSize.width, height: height(forWidth: targetSize.width))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        switch kind {
        case .separator:
            separator.frame = CGRect(x: 0, y: 8, width: bounds.width, height: 1)
        case .compass:
            compass?.frame = bounds
        case .text:
            let width = textFrameWidth(bounds.width)
            let textHeight = textView.height(forWidth: width)
            textView.frame = CGRect(x: (bounds.width - width) / 2, y: 0, width: width, height: textHeight)
            if showsMenorah {
                let height = menorahHeight(bounds.width)
                menorah.frame = CGRect(x: 8, y: textHeight + 8, width: bounds.width - 16, height: height - 16)
            }
        }
    }
}

extension SiddurRowCell {
    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

/// The compass, as the Android siddur's: its instructions in yellow on black over a compass that turns with the phone.
final class SiddurCompassView: UIView, CLLocationManagerDelegate {

    private let label = UILabel()
    private let image = UIImageView(image: UIImage(named: "compass"))
    private let locationManager = CLLocationManager()
    /// The heading, unwrapped so turning across north takes the short way
    private var unwrappedHeading: CGFloat?
    private var lastHeading: CGFloat = 0

    var instructions: String {
        get { label.text ?? "" }
        set { label.text = newValue }
    }

    init() {
        super.init(frame: .zero)
        backgroundColor = .black
        label.textColor = .yellow
        label.textAlignment = .center
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        image.contentMode = .scaleAspectFit
        image.isAccessibilityElement = true
        image.accessibilityLabel = "Compass"
        addSubview(label)
        addSubview(image)
        locationManager.delegate = self
        locationManager.headingFilter = 1
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard CLLocationManager.headingAvailable() else { return }
        if window == nil {
            locationManager.stopUpdatingHeading()
        } else {
            locationManager.startUpdatingHeading()
        }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let inner = width - 32
        let text = label.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude)).height
        return 16 + ceil(text) + (inner * 0.8).rounded() + 16
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inner = bounds.width - 32
        let text = ceil(label.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude)).height)
        label.frame = CGRect(x: 16, y: 16, width: inner, height: text)
        let side = (inner * 0.8).rounded()
        // bounds and center, not frame: the image is turned
        image.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        image.center = CGPoint(x: bounds.midX, y: label.frame.maxY + side / 2)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }
        let heading = CGFloat(newHeading.trueHeading > 0 ? newHeading.trueHeading : newHeading.magneticHeading)
        if let unwrapped = unwrappedHeading {
            var delta = heading - lastHeading
            if delta > 180 { delta -= 360 }
            if delta < -180 { delta += 360 }
            unwrappedHeading = unwrapped + delta
        } else {
            unwrappedHeading = heading
        }
        lastHeading = heading
        let angle = -(unwrappedHeading ?? 0) * .pi / 180
        UIView.animate(withDuration: 0.6, delay: 0, usingSpringWithDamping: 0.5, initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.image.transform = CGAffineTransform(rotationAngle: angle)
        }
    }
}
