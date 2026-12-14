//
//  SiddurTextView.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  The text of a siddur row, as the Android siddur's BigFirstWordsText: a paragraph opens with its first word or two in big letters,
//  with the first two lines of text beside them.
//
//  It is one text view, so selecting, copying and VoiceOver get the whole paragraph in order. The big words stay in the text but take
//  no room (their glyphs are null), and are drawn apart, at the top of the paragraph on the side the text starts from; the lines beside
//  them are narrowed by the text container, so they stay part of the paragraph and are justified like the rest of it.
//

import UIKit

extension NSAttributedString.Key {
    /// Big first words drawn apart: in the text, but laid out as nothing
    fileprivate static let siddurHidden = NSAttributedString.Key("siddurHidden")
}

/// How much bigger a paragraph's first words are than the rest of it (Android's BIG_WORDS_SCALE).
let bigWordsScale: CGFloat = 1.4

/// Space between the big words and the text beside them (Android's BIG_WORDS_GAP).
private let bigWordsGap: CGFloat = 8

/// A text container whose lines are narrowed where they start beside a paragraph's big words.
final class BigWordsTextContainer: NSTextContainer {
    struct Band {
        /// The top of the paragraph's first line
        var top: CGFloat
        /// How tall the big words are: lines starting above top + height are beside them
        var height: CGFloat
        /// The room the big words take, gap included
        var inset: CGFloat
        /// On the right (right-to-left text) or on the left
        var onRight: Bool
    }

    var bands: [Band] = []

    override var isSimpleRectangularTextContainer: Bool { bands.isEmpty }

    override func lineFragmentRect(forProposedRect proposedRect: CGRect, at characterIndex: Int, writingDirection baseWritingDirection: NSWritingDirection, remaining remainingRect: UnsafeMutablePointer<CGRect>?) -> CGRect {
        var rect = super.lineFragmentRect(forProposedRect: proposedRect, at: characterIndex, writingDirection: baseWritingDirection, remaining: remainingRect)
        for band in bands where rect.minY >= band.top - 0.5 && rect.minY < band.top + band.height {
            rect.size.width -= band.inset
            if !band.onRight {
                rect.origin.x += band.inset
            }
        }
        return rect
    }
}

final class SiddurTextView: UITextView, NSLayoutManagerDelegate, UITextViewDelegate {

    /// A paragraph's big first words: where they are in the text, and the label they are drawn in.
    private struct BigWords {
        var range: NSRange
        var band: Int
        var label: UILabel
        var size: CGSize
    }

    private let storage = NSTextStorage()
    private let bigWordsLayoutManager = NSLayoutManager()
    private let container = BigWordsTextContainer(size: .zero)
    private var base = NSAttributedString()
    private var bigWordCount = 0
    private var isRtl = true
    private var preparedWidth: CGFloat = -1
    private var bigWords: [BigWords] = []
    private var labelPool: [UILabel] = []

    init() {
        storage.addLayoutManager(bigWordsLayoutManager)
        bigWordsLayoutManager.addTextContainer(container)
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        container.lineFragmentPadding = 0
        super.init(frame: .zero, textContainer: container)
        bigWordsLayoutManager.delegate = self
        delegate = self
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        clipsToBounds = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Shows [text] (its styles already resolved to fonts and colors), with the first [bigWordCount] words of each paragraph big.
    func set(text: NSAttributedString, bigWordCount: Int, isRtl: Bool) {
        base = text
        self.bigWordCount = bigWordCount
        self.isRtl = isRtl
        preparedWidth = -1
        setNeedsLayout()
    }

    /// The height the text needs at [width] (the view's whole width, insets included).
    func height(forWidth width: CGFloat) -> CGFloat {
        prepare(width: width)
        bigWordsLayoutManager.ensureLayout(for: container)
        var bottom = bigWordsLayoutManager.usedRect(for: container).maxY
        for big in bigWords {
            let band = container.bands[big.band]
            bottom = max(bottom, band.top + band.height)
        }
        return ceil(bottom) + textContainerInset.top + textContainerInset.bottom
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        prepare(width: bounds.width)
        placeBigWords()
    }

    // MARK: Laying out the big words

    private func prepare(width: CGFloat) {
        guard width > 0, width != preparedWidth else { return }
        preparedWidth = width
        let inner = max(0, width - textContainerInset.left - textContainerInset.right)
        container.size = CGSize(width: inner, height: .greatestFiniteMagnitude)
        container.bands = []
        bigWords.forEach { $0.label.removeFromSuperview(); labelPool.append($0.label) }
        bigWords = []
        storage.setAttributedString(base)
        let justify = takeJustification()
        if bigWordCount > 0 {
            layOutBigWords(width: inner)
        }
        if justify {
            fillLines()
        }
        placeBigWords()
    }

    // MARK: Justifying by the spaces between words

    /**
     * Whether the text is justified, which is then taken off it: TextKit justifies a line with few words by spacing out its letters too,
     * where the Android siddur only widens the spaces between the words. The text is laid out unjustified and its lines filled out
     * with fillLines.
     */
    private func takeJustification() -> Bool {
        var justified = false
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let style = value as? NSParagraphStyle, style.alignment == .justified else { return }
            justified = true
            let natural = style.mutableCopy() as! NSMutableParagraphStyle
            natural.alignment = .natural
            storage.addAttribute(.paragraphStyle, value: natural, range: range)
        }
        return justified
    }

    /**
     * Fills out every line that doesn't end its paragraph by widening the spaces between its words (a little short of the line, so it
     * never wraps). Widening a line's spaces doesn't move its break, nor those of the lines after it.
     */
    private func fillLines() {
        let text = storage.string as NSString
        var fills: [(NSRange, CGFloat)] = []
        bigWordsLayoutManager.enumerateLineFragments(forGlyphRange: bigWordsLayoutManager.glyphRange(for: container)) { rect, usedRect, _, glyphRange, _ in
            let characters = self.bigWordsLayoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            let end = NSMaxRange(characters)
            // a paragraph's last line stays as it is
            if end >= text.length || [10, 0x2028, 0x2029].contains(text.character(at: end - 1)) { return }
            var last = end
            while last > characters.location && SiddurTextView.isSpace(text.character(at: last - 1)) { last -= 1 }
            var spaces: [Int] = []
            for i in characters.location..<last where text.character(at: i) == 32 && self.storage.attribute(.siddurHidden, at: i, effectiveRange: nil) == nil {
                spaces.append(i)
            }
            let extra = rect.width - usedRect.width - 0.5
            guard !spaces.isEmpty, extra > 0 else { return }
            let each = extra / CGFloat(spaces.count)
            fills.append(contentsOf: spaces.map { (NSRange(location: $0, length: 1), each) })
        }
        guard !fills.isEmpty else { return }
        storage.beginEditing()
        for (range, kern) in fills {
            storage.addAttribute(.kern, value: kern, range: range)
        }
        storage.endEditing()
    }

    /**
     * Lays out the big first words of every paragraph (paragraphs are split by a blank line).
     *
     * Each paragraph's first lines, as many as the big words are tall (two), are narrowed by the big words' width. Where that doesn't
     * work, the big words are just bigger in the text, on the first line: big words wider than half the line (very big text, where the
     * column beside them would be too narrow to read), or fewer than two lines beside them in a paragraph of more than one line.
     */
    private func layOutBigWords(width: CGFloat) {
        let text = storage.string as NSString
        var paragraphStart = 0
        while paragraphStart < text.length {
            let separator = text.range(of: "\n\n", range: NSRange(location: paragraphStart, length: text.length - paragraphStart))
            let paragraphEnd = separator.location == NSNotFound ? text.length : separator.location
            let start = paragraphStart
            paragraphStart = paragraphEnd + 2
            guard let big = SiddurTextView.bigWordsRange(text, start, paragraphEnd, bigWordCount) else { continue }

            let bigText = scaled(storage.attributedSubstring(from: big), by: bigWordsScale)
            let bigRect = bigText.boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            let bigSize = CGSize(width: ceil(bigRect.width), height: ceil(bigRect.height))
            let inset = bigSize.width + bigWordsGap
            if inset > width / 2 {
                makeInline(big)
                continue
            }

            // the space after the big words would show at the start of the first line, so it is hidden with them
            var hiddenEnd = NSMaxRange(big)
            while hiddenEnd < paragraphEnd, SiddurTextView.isSpace(text.character(at: hiddenEnd)), text.character(at: hiddenEnd) != 10 {
                hiddenEnd += 1
            }
            let hidden = NSRange(location: big.location, length: hiddenEnd - big.location)
            storage.addAttribute(.siddurHidden, value: true, range: hidden)

            let top = lineTop(at: start)
            container.bands.append(.init(top: top, height: bigSize.height, inset: inset, onRight: isRtl))
            invalidate(from: start)

            let paragraph = NSRange(location: start, length: paragraphEnd - start)
            let lines = lineRects(in: paragraph)
            let beside = lines.filter { $0.minY < top + bigSize.height }.count
            if beside < 2 && lines.count > 1 {
                container.bands.removeLast()
                storage.removeAttribute(.siddurHidden, range: hidden)
                makeInline(big)
                continue
            }
            if lines.count == 1, let line = lines.first {
                // A paragraph of one line (such as Hodu): what comes after it starts below the big words
                let style = (storage.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle ?? .default).mutableCopy() as! NSMutableParagraphStyle
                style.paragraphSpacing = max(0, top + bigSize.height - line.maxY)
                storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: min(text.length, paragraphEnd + 1) - start))
                invalidate(from: start)
            }
            let label = labelPool.popLast() ?? UILabel()
            label.attributedText = withoutHidden(bigText)
            label.isAccessibilityElement = false
            label.numberOfLines = 1
            addSubview(label)
            bigWords.append(.init(range: big, band: container.bands.count - 1, label: label, size: bigSize))
        }
        updateBigWordsSelection()
    }

    private func placeBigWords() {
        for big in bigWords where big.band < container.bands.count {
            let band = container.bands[big.band]
            let x = band.onRight ? textContainerInset.left + container.size.width - big.size.width : textContainerInset.left
            big.label.frame = CGRect(x: x, y: textContainerInset.top + band.top, width: big.size.width, height: big.size.height)
        }
    }

    /// The big words bigger in the text itself, on the paragraph's first line.
    private func makeInline(_ range: NSRange) {
        storage.replaceCharacters(in: range, with: scaled(storage.attributedSubstring(from: range), by: bigWordsScale))
        invalidate(from: range.location)
    }

    private func scaled(_ text: NSAttributedString, by scale: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        result.enumerateAttribute(.font, in: NSRange(location: 0, length: result.length)) { value, range, _ in
            if let font = value as? UIFont {
                result.addAttribute(.font, value: font.withSize(font.pointSize * scale), range: range)
            }
        }
        return result
    }

    private func withoutHidden(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        result.removeAttribute(.siddurHidden, range: NSRange(location: 0, length: result.length))
        return result
    }

    private func invalidate(from location: Int) {
        let range = NSRange(location: location, length: storage.length - location)
        bigWordsLayoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
    }

    private func lineTop(at characterIndex: Int) -> CGFloat {
        let glyph = bigWordsLayoutManager.glyphIndexForCharacter(at: characterIndex)
        return bigWordsLayoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
    }

    private func lineRects(in characters: NSRange) -> [CGRect] {
        let glyphs = bigWordsLayoutManager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        var rects: [CGRect] = []
        bigWordsLayoutManager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
            rects.append(rect)
        }
        return rects
    }

    private static func isSpace(_ c: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(c) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    /// Where the first [count] words of text[from, to) are, or nil if there is no text after them. The big words stop at a line break.
    static func bigWordsRange(_ text: NSString, _ from: Int, _ to: Int, _ count: Int) -> NSRange? {
        var i = from
        while i < to && isSpace(text.character(at: i)) { i += 1 }
        let start = i
        var words = 0
        while i < to {
            while i < to && !isSpace(text.character(at: i)) { i += 1 }
            words += 1
            if words == count { break }
            var next = i
            while next < to && isSpace(text.character(at: next)) && text.character(at: next) != 10 { next += 1 }
            if next >= to || text.character(at: next) == 10 { break }
            i = next
        }
        if i == start || text.substring(with: NSRange(location: i, length: to - i)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }
        return NSRange(location: start, length: i - start)
    }

    // MARK: The hidden big words take no room

    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>, properties props: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes charIndexes: UnsafePointer<Int>, font aFont: UIFont, forGlyphRange glyphRange: NSRange) -> Int {
        guard let textStorage = layoutManager.textStorage else { return 0 }
        var hiddenRange = NSRange(location: NSNotFound, length: 0)
        var anyHidden = false
        for i in 0..<glyphRange.length {
            let index = charIndexes[i]
            if !NSLocationInRange(index, hiddenRange) {
                if textStorage.attribute(.siddurHidden, at: index, longestEffectiveRange: &hiddenRange, in: NSRange(location: 0, length: textStorage.length)) == nil {
                    hiddenRange = NSRange(location: NSNotFound, length: 0)
                    continue
                }
            }
            anyHidden = true
            break
        }
        guard anyHidden else { return 0 }
        let properties = UnsafeMutablePointer<NSLayoutManager.GlyphProperty>.allocate(capacity: glyphRange.length)
        defer { properties.deallocate() }
        for i in 0..<glyphRange.length {
            properties[i] = textStorage.attribute(.siddurHidden, at: charIndexes[i], effectiveRange: nil) != nil ? .null : props[i]
        }
        layoutManager.setGlyphs(glyphs, properties: properties, characterIndexes: charIndexes, font: aFont, forGlyphRange: glyphRange)
        return glyphRange.length
    }

    // MARK: Selection also paints the big words

    func textViewDidChangeSelection(_ textView: UITextView) {
        updateBigWordsSelection()
    }

    private func updateBigWordsSelection() {
        let selected = selectedRange
        for big in bigWords {
            let isSelected = selected.length > 0 && NSIntersectionRange(selected, big.range).length > 0
            big.label.backgroundColor = isSelected ? tintColor.withAlphaComponent(0.25) : .clear
        }
    }
}
