//
//  SiddurTextStyle.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  How a siddur row's text looks, as the Android siddur's SiddurRow: its font, size, color, alignment and direction.
//

import UIKit

enum SiddurTextStyle {

    /// The text sizes pinching goes between (Android's TEXT_SIZES).
    static let textSizes: ClosedRange<CGFloat> = 18...45
    /// The text size a new install has, and Cmd 0 goes back to.
    static let defaultTextSize: CGFloat = 24
    /// A key's step of the text size (Cmd + and -): 10 steps from the smallest to the largest.
    static let textStep: CGFloat = 1.1

    /// The row's background when highlighted, and its text color on it.
    static let highlightBackground = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0xDA / 255, green: 0xA5 / 255, blue: 0x20 / 255, alpha: 1) : UIColor(red: 0xCC / 255, green: 0xE6 / 255, blue: 1, alpha: 1) }
    static let highlightText = UIColor { $0.userInterfaceStyle == .dark ? .black : .label }
    /// The background of the info rows, which open and close.
    static let infoBackground = UIColor.systemGray4

    /// The prayer's font at [size], as chosen in the settings.
    static func prayerFont(size: CGFloat, preference: String?) -> UIFont {
        let name: String?
        switch preference ?? "Guttman Keren" {
        case "Guttman Keren": name = "KerenSofer"
        case "Taamey D": name = "FrankSofer"
        default: name = nil
        }
        return name.flatMap { UIFont(name: $0, size: size) } ?? .systemFont(ofSize: size)
    }

    static func font(for row: HighlightString, textSize: CGFloat, preference: String?) -> UIFont {
        switch row.type {
        case .category: return UIFont(name: "GuttmanMantovaBold", size: textSize + 8) ?? .boldSystemFont(ofSize: textSize + 8)
        case .instruction: return UIFont(name: "Spectral-Bold", size: textSize - 6) ?? .boldSystemFont(ofSize: textSize - 6)
        default: return prayerFont(size: textSize, preference: preference)
        }
    }

    static func textColor(for row: HighlightString) -> UIColor {
        row.shouldBeHighlighted ? highlightText : .label
    }

    /// Right to left if the text's first strong character is.
    static func isRtl(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            if let rtl = strongIsRtl(scalar) { return rtl }
        }
        return false
    }

    /// true for a right to left letter (Hebrew, Arabic, and their presentation forms), false for another letter, nil for anything else.
    static func strongIsRtl(_ scalar: Unicode.Scalar) -> Bool? {
        switch scalar.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: return true
        default: return scalar.properties.isAlphabetic ? false : nil
        }
    }

    /// A prayer with any Hebrew in it runs right to left, even when it opens with an English line ("The Shaliach Tzibur repeats:").
    /// In it, a line that opens and ends in English is kept left to right, so its words and punctuation stay in order, and it
    /// sits on the right like the Hebrew. A line that opens or ends in Hebrew ("say quietly: בָּרוּךְ...") stays right to left.
    static func prayerRunsRightToLeft(_ text: NSMutableAttributedString) -> Bool {
        let string = text.string as NSString
        guard text.string.unicodeScalars.contains(where: { strongIsRtl($0) == true }) else { return false }
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: [.byParagraphs]) { line, range, _, _ in
            guard let line, isRtl(line) == false, line.unicodeScalars.reversed().compactMap(strongIsRtl).first == false else { return }
            text.addAttribute(.writingDirection, value: [NSWritingDirection.leftToRight.rawValue | NSWritingDirectionFormatType.embedding.rawValue], range: range)
        }
        return true
    }

    /// The space above and below a row: it grows with the text, 16 at the default size (Android: textSize * 2 / 3). Sideways it stays 16.
    static func insets(textSize: CGFloat) -> UIEdgeInsets {
        let vertical = (textSize * 2 / 3).rounded()
        return UIEdgeInsets(top: vertical, left: 16, bottom: vertical, right: 16)
    }

    /// The text the row shows: an info row its summary (and its text when open), with the row's fonts and colors on it.
    static func attributedText(for row: HighlightString, textSize: CGFloat, preference: String?, isExpanded: Bool) -> (text: NSAttributedString, isRtl: Bool) {
        var content = row.content
        switch row.type {
        case .info, .inverseInfo:
            // info opens when tapped; inverse info starts open
            let open = row.type == .info ? isExpanded : !isExpanded
            let summary = row.summary ?? ""
            let shown = NSMutableAttributedString(string: (open ? "▼ " : "▲ ") + summary)
            if open { shown.append(content) }
            content = shown
        default:
            break
        }
        let isPrayer = row.type != .category && row.type != .instruction && row.type != .info && row.type != .inverseInfo
        let isRtl: Bool
        if isPrayer {
            let prayer = NSMutableAttributedString(attributedString: content)
            isRtl = prayerRunsRightToLeft(prayer)
            content = prayer
        } else {
            isRtl = Self.isRtl(content.string)
        }
        let font = font(for: row, textSize: textSize, preference: preference)
        let color = textColor(for: row)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = row.type == .category || row.type == .instruction ? .center : .justified
        paragraph.baseWritingDirection = isRtl ? .rightToLeft : .leftToRight
        // the line with a paragraph's big first words grows to fit them, and no line is squeezed below 1.2 times the size
        paragraph.minimumLineHeight = (font.pointSize * 1.2).rounded()
        return (resolve(content, font: font, color: color, paragraph: paragraph), isRtl)
    }

    /// The row's font, color and paragraph style on [content], with its smaller and bold parts in that font.
    static func resolve(_ content: NSAttributedString, font: UIFont, color: UIColor, paragraph: NSParagraphStyle) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: content)
        let all = NSRange(location: 0, length: result.length)
        result.addAttributes([.font: font, .paragraphStyle: paragraph], range: all)
        // the row's color, except where the text has its own
        content.enumerateAttribute(.foregroundColor, in: all) { value, range, _ in
            if value == nil { result.addAttribute(.foregroundColor, value: color, range: range) }
        }
        content.enumerateAttribute(.siddurRelativeSize, in: all) { value, range, _ in
            if let scale = value as? CGFloat { result.addAttribute(.font, value: font.withSize(font.pointSize * scale), range: range) }
        }
        content.enumerateAttribute(.siddurBold, in: all) { value, range, _ in
            guard value != nil else { return }
            result.enumerateAttribute(.font, in: range) { fontValue, fontRange, _ in
                guard let partFont = fontValue as? UIFont else { return }
                if let bold = partFont.fontDescriptor.withSymbolicTraits(.traitBold), UIFont(descriptor: bold, size: partFont.pointSize).fontName != partFont.fontName {
                    result.addAttribute(.font, value: UIFont(descriptor: bold, size: partFont.pointSize), range: fontRange)
                } else {
                    // the font has no bold: thicken its strokes
                    result.addAttribute(.strokeWidth, value: -4, range: fontRange)
                }
            }
        }
        return result
    }
}
